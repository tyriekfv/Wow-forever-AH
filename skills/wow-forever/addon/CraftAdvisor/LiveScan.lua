-- CraftAdvisor: "Refresh my items" - LIVE listings of the items that matter to this account
-- (own auctions + outputs and reagents of every scanned character's recipes).
-- One click = one pass over that list with ordinary per-item AH searches
-- (C_AuctionHouse.SendSearchQuery, as Auctionator's shopping list does): no 15-min
-- limit, only the normal AH throttle. It never repeats by itself; clicking again stops it.
-- Saved per item in market.live.items[id] with its own time t; analyze.ps1 uses an
-- item's live entry instead of the snapshot when it is newer.
-- (A full scan is a snapshot the server refreshes rarely; this is the price right now.)
local _, ns = ...
local Market = ns.Market

local LIVE_KEEP = 3 * 86400   -- live entries older than this are dropped at the next refresh
local LIVE_TIMEOUT = 6        -- seconds to wait for one item's results
local LIVE_WAIT = 15          -- seconds to wait for an item's key info before skipping it
local LIVE_TRIES = 3          -- searches per item when the server answers with an empty, not-final result
local LIVE_PAGES = 4          -- extra result pages requested for deep markets
-- The AH request channel is shared with the player and other addons, and going over it puts the whole
-- AH into "doing that too fast" (blocks the player's own posts). IsThrottledMessageSystemReady only says
-- "one may go now", so we also keep our own gap and back off after a dropped message.
local LIVE_SPACING = 1.5      -- seconds between two of our requests
local LIVE_BACKOFF = 10       -- pause after the client reports a dropped (throttled) message

-- state of the running pass; UI.lua reads busy, queue, done, none, failed, state
local live = { busy = false, queue = {}, seen = {}, idx = 0, done = 0, none = 0, failed = 0, token = 0,
               lastSend = 0, backoffUntil = 0, state = "" }
ns.live = live

local function LiveData()
    local m = Market()
    m.live = m.live or {}
    m.live.items = m.live.items or {}
    return m.live
end

-- also called by AhLog.lua when own auctions arrive during a pass
function ns.LiveAdd(id)
    id = tonumber(id)
    if not id or live.seen[id] then return end
    local it = CraftAdvisorDB.items and CraftAdvisorDB.items[id]
    if it and it.vendorBuy then return end            -- a merchant sells it: the AH price doesn't decide anything
    if select(14, GetItemInfo(id)) == 1 then return end -- bind on pickup: never on the AH
    live.seen[id] = true
    table.insert(live.queue, id)
end
local LiveAdd = ns.LiveAdd

local function LiveFillQueue()
    for _, o in pairs(ns.owned) do LiveAdd(o.id) end   -- own auctions first
    for _, c in pairs(CraftAdvisorDB.chars or {}) do
        for _, p in pairs(c.professions or {}) do
            for _, r in ipairs(p.recipes or {}) do
                LiveAdd(r.output)
                for _, rg in ipairs(r.reagents or {}) do LiveAdd(rg.id) end
            end
        end
    end
end

function ns.LiveProgress()   -- finished items, plus half an item once its search is out
    local n = #live.queue
    local cur = (live.cur and live.cur.sent) and 0.5 or 0
    return n > 0 and math.min(1, (live.done + live.none + live.failed + cur) / n) or 0
end

local function LiveEnd(msg)
    live.busy, live.cur = false, nil
    live.token = live.token + 1
    local got = live.done + live.none
    if got > 0 then LiveData().time = time() end
    print(string.format("|cff33ff99CraftAdvisor|r %s: %d item(s) refreshed (%d listed, %d not on the AH now)%s.", msg, got,
        live.done, live.none, (live.failed > 0 and string.format(", %d no answer", live.failed) or "") ..
        ((live.drops or 0) > 0 and string.format(", AH said 'too fast' %d time(s)", live.drops) or "")))
    if got > 0 then StaticPopup_Show("CRAFTADVISOR_SAVE") end
end

local LiveNext
local function LiveItemDone(result)   -- result: "done" | "none" | "failed"
    live[result] = live[result] + 1
    live.cur = nil
    live.token = live.token + 1
    C_Timer.After(0, LiveNext)
end

local function LiveSave(c, rows, total, partial)
    local e
    if #rows == 0 then
        e = { t = time(), none = true }
    else
        local owners, s = {}, 0
        for _, r in ipairs(rows) do
            for _, name in ipairs(r[3] or {}) do if not owners[name] then owners[name] = true; s = s + 1 end end
            if r[4] and r[4] > s then s = r[4] end   -- a commodity price row lists only some of its owners
        end
        e = ns.PriceStats(rows)
        e.t, e.n, e.s = time(), #rows, s
        if total and total > e.q then e.q = total end   -- server total, when not every page was loaded
        e.partial = partial or nil
    end
    e.name = GetItemInfo(c.id)
    LiveData().items[c.id] = e
    LiveItemDone(e.none and "none" or "done")
end

local LiveSend, LiveSafe, LiveError

-- run send() once our own gap, a back-off and the client throttle all allow it; live.state says what we wait for
local function LiveGate(c, send)
    local token = live.token
    local function try()
        if not (live.busy and live.token == token and live.cur == c) then return end
        if not ns.ahOpen then return LiveEnd("AH closed - stopped") end
        local now, AH = GetTime(), C_AuctionHouse
        if now < live.backoffUntil then
            live.state = string.format("AH said 'too fast' - pause %ds", math.ceil(live.backoffUntil - now))
        elseif now - live.lastSend < LIVE_SPACING then
            live.state = "pacing"
        elseif AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
            live.state = "AH busy (other requests)"
        else
            live.lastSend = now
            local ok, err = pcall(send)
            if not ok then LiveError(err) end
            return
        end
        C_Timer.After(0.2, try)
    end
    try()
end

local function LiveWaitTimeout(c)
    local token = live.token
    C_Timer.After(LIVE_TIMEOUT, function()
        if not (live.busy and live.token == token and live.cur == c) then return end
        if c.pages > 0 then   -- an extra page never came: keep the pages already loaded
            c.noMore = true
            LiveSafe(c.isCommodity, c.isCommodity and c.id or c.key)
        else
            LiveItemDone("failed")
        end
    end)
end

-- the server sometimes answers a search with an empty, not-final result: search again (as Auctionator does)
local function LiveRetry(c)
    c.tries = c.tries + 1
    if c.tries >= LIVE_TRIES then return LiveItemDone("failed") end
    live.token = live.token + 1
    c.started = GetTime()
    LiveSend()
end

local function LiveOnResults(isCommodity, ref)
    local c = live.cur
    if not (live.busy and c and c.sent) then return end
    local AH = C_AuctionHouse
    local id = isCommodity and ref or (type(ref) == "table" and ref.itemID)
    if id ~= c.id then return end   -- another addon's or the AH window's search
    c.isCommodity = isCommodity
    local key = c.key
    local has = AH.HasSearchResults(key)
    local full, n, total
    if isCommodity then
        full = AH.HasFullCommoditySearchResults(id)
        n = AH.GetNumCommoditySearchResults(id) or 0
        total = AH.GetCommoditySearchResultsQuantity(id) or 0
    else
        full = AH.HasFullItemSearchResults(key)
        n = AH.GetNumItemSearchResults(key) or 0
        total = AH.GetItemSearchResultsQuantity(key) or 0
    end
    if not has or (not full and n == 0) then return LiveRetry(c) end
    if not full and c.pages < LIVE_PAGES and not c.noMore then   -- deep market: load more pages, the cheap ones come first
        local more = isCommodity and AH.RequestMoreCommoditySearchResults or AH.RequestMoreItemSearchResults
        if more then
            c.pages = c.pages + 1
            live.token = live.token + 1
            LiveGate(c, function()
                live.state = "loading more results"
                LiveWaitTimeout(c)
                more(isCommodity and id or key)
            end)
            return
        end
    end
    local rows = {}
    for i = 1, n do
        if isCommodity then
            local r = AH.GetCommoditySearchResultInfo(id, i)
            if r and r.unitPrice and (r.quantity or 0) > 0 then
                table.insert(rows, { r.unitPrice, r.quantity, r.owners, r.totalNumberOfOwners })
            end
        else
            -- non-commodity: buyoutAmount is PER UNIT, also when a row holds several (checked against the full
            -- scan: dividing by quantity gave quivers at 1c instead of ~80c)
            local r = AH.GetItemSearchResultInfo(key, i)
            if r and r.buyoutAmount and r.buyoutAmount > 0 and (r.quantity or 0) > 0 then
                table.insert(rows, { r.buyoutAmount, r.quantity, r.owners, r.totalNumberOfOwners })
            end
        end
    end
    LiveSave(c, rows, total, not full)
end

LiveSafe = function(isCommodity, ref)   -- search result events: show an error once instead of hiding it
    local ok, err = pcall(LiveOnResults, isCommodity, ref)
    if not ok then LiveError(err) end
end

local LiveSendRaw
-- every step of a refresh runs from timers/events, where a Lua error would vanish silently
-- (script errors are hidden by default): show it once and skip the item instead of hanging
LiveError = function(err)
    if not live.errShown then live.errShown = true; print("|cffff4444CraftAdvisor refresh error:|r " .. tostring(err)) end
    if live.busy and live.cur then LiveItemDone("failed") end
end
LiveSend = function()
    local ok, err = pcall(LiveSendRaw)
    if not ok then LiveError(err) end
end

LiveSendRaw = function()
    local c = live.cur
    if not (live.busy and c) then return end
    if not ns.ahOpen then return LiveEnd("AH closed - stopped") end
    local AH = C_AuctionHouse
    -- the server ignores searches for an item whose key info isn't cached yet (see Auctionator's SearchScan);
    -- asking for it starts the loading
    if not AH.GetItemKeyInfo(c.key) then
        if GetTime() - c.started > LIVE_WAIT then return LiveItemDone("failed") end
        live.state = "loading item info"
        local token = live.token
        C_Timer.After(0.2, function() if live.token == token then LiveSend() end end)
        return
    end
    -- cheapest first for commodities and gear alike (as Blackthornes does). Not GetItemCommodityStatus:
    -- on this client it takes an ItemLocation (an item in the bags) and raises for an item ID.
    local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
    LiveGate(c, function()
        c.sent = true
        live.state = "waiting for the answer"
        LiveWaitTimeout(c)
        AH.SendSearchQuery(c.key, { { sortOrder = order, reverseSort = false } }, false)
    end)
end

-- the client dropped a throttled AH message (ours or anyone's): pause, then search the current item again
local function LiveOnDropped()
    if not live.busy then return end
    live.backoffUntil = GetTime() + LIVE_BACKOFF
    live.drops = (live.drops or 0) + 1
    local c = live.cur
    if c and c.sent then LiveRetry(c) end
end

LiveNext = function()
    if not live.busy then return end
    if not ns.ahOpen then return LiveEnd("AH closed - stopped") end
    live.idx = live.idx + 1
    local id = live.queue[live.idx]
    if not id then return LiveEnd("my items refreshed") end
    live.cur = { id = id, key = C_AuctionHouse.MakeItemKey(id), started = GetTime(), tries = 0, pages = 0 }
    LiveSend()
end

function ns.RefreshMyItems()
    if live.busy then return LiveEnd("stopped") end   -- the button doubles as Stop
    if not ns.ahOpen then return print("CraftAdvisor: open the auction house first") end
    if ns.marketBusy then return print("CraftAdvisor: wait until the market scan is read") end
    local AH = C_AuctionHouse
    if not (AH and AH.SendSearchQuery and AH.MakeItemKey and AH.GetItemKeyInfo) then
        return print("CraftAdvisor: this client has no item search API")
    end
    live.queue, live.seen = {}, {}
    LiveFillQueue()
    if #live.queue == 0 then return print("CraftAdvisor: no items to refresh yet - press Scan professions first.") end
    local d = LiveData()
    for id, e in pairs(d.items) do if time() - (tonumber(e.t) or 0) > LIVE_KEEP then d.items[id] = nil end end
    live.idx, live.done, live.none, live.failed, live.errShown, live.drops = 0, 0, 0, 0, nil, 0
    live.state = "starting"
    live.busy = true
    -- own auctions join the list when the server answers (AhLog.lua ReadOwned -> LiveAdd)
    if AH.QueryOwnedAuctions then pcall(AH.QueryOwnedAuctions, {}); live.lastSend = GetTime() end
    print(string.format("|cff33ff99CraftAdvisor|r refreshing %d item(s) - keep the AH open (about %d s)...", #live.queue,
        math.ceil(#live.queue * (LIVE_SPACING + 0.3))))
    LiveNext()
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
ns.On("AUCTION_HOUSE_CLOSED", function()
    if live.busy then LiveEnd("AH closed - stopped") end
end)
for _, e in ipairs({ "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if live.busy then LiveSafe(true, arg1) end end)
end
for _, e in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if live.busy then LiveSafe(false, arg1) end end)
end
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", LiveOnDropped)
