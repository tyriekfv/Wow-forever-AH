-- CraftAdvisor: trade queue at the auction house.
--
-- ONE press of Next (the button or its key binding) = ONE auction house action: buy, post or cancel.
-- WoW allows these protected calls only from a click / key press, one per press, and this file never
-- makes them any other way (no loops, no timers). Everything else (live searches, reading bags) is
-- ordinary addon work, done in between so that Next always has a checked action ready.
--
-- Steps (CraftAdvisorDB.queue.steps, kept across Reloads) come from:
--   plan     the plan Claude wrote (Plan.lua, loaded on login / Reload)
--   snipe    listings far below market value in the last market scan (resold afterwards)
--   de       gear cheaper than its disenchant value (TSM "Destroy"), if this character can disenchant
--   vendor   listings cheaper than a merchant pays for them
--   undercut own auctions priced above market (cancel, then repost at market)
--   clear    buyouts of other players' listings below market, before a post (when feasible)
--   resell   items bought through the queue (and enchanting mats) to post
-- Nothing is ever undercut: posts go up at the market price. Listings below market are bought out first when
-- reselling them at market pays and the cost fits the budget; otherwise the post goes up at market anyway.
-- Before every action the item is searched live and the action is offered only if the live listing
-- still meets the step's limit (buy: at or below max; post: market not below the floor).
local _, ns = ...
local AH_CUT = ns.AH_CUT
local Settings = ns.Settings

local DISENCHANT = 13262
local SPACING = 1.5            -- seconds between two of our searches (shared AH request channel)
local SEARCH_TIMEOUT, SEARCH_TRIES, KEY_WAIT = 6, 3, 15
local ACTION_TIMEOUT = 8       -- seconds to wait for the server to confirm an action

local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
local UseSlot = (C_Container and C_Container.UseContainerItem) or UseContainerItem

-- enchanting materials of the original game (dusts, essences, shards, Nexus Crystal): "Post resale items" includes them
local ENCHANT_MATS = {}
for _, id in ipairs({ 10940, 11083, 11137, 11176, 16204, 10938, 10939, 10998, 11082, 11134, 11135, 11174, 11175, 16202, 16203,
    10978, 11084, 11138, 11139, 11177, 11178, 14343, 14344, 20725 }) do ENCHANT_MATS[id] = true end

local function Money(c) return ns.Money(c and math.floor(c + 0.5)) end
local function Name(id) return (GetItemInfo(id)) or ("item " .. tostring(id)) end
local function StepName(s) return ns.FullName(s.id, s.var) end   -- with the ending (s.var, Endings.lua) when the step has one

---------------------------------------------------------------------------
-- Queue (saved)
---------------------------------------------------------------------------
local function Q()
    local q = CraftAdvisorDB.queue
    if type(q) ~= "table" then q = {}; CraftAdvisorDB.queue = q end
    q.steps = q.steps or {}
    q.resell = q.resell or {}   -- [id] = qty bought through the queue to resell on the AH
    q.vendor = q.vendor or {}   -- [id] = qty bought to sell to a merchant
    q.de = q.de or {}           -- [id] = qty bought to disenchant
    q.cost = q.cost or {}       -- [id] = { qty, paid } bought through the queue (cost basis for floors)
    return q
end
ns.TradeQueue = Q

local function Remove(step)
    local steps = Q().steps
    for i, s in ipairs(steps) do if s == step then table.remove(steps, i); return end end
end
-- how many presses a step takes. Stackable items are bought in one go (press for the price, press to confirm) and posted in
-- one; everything else is one auction per item and press. nil while the game hasn't loaded the item
local function Stackable(id) local n = select(8, GetItemInfo(id)); if n then return n > 1 end end
function ns.Presses(s)
    if s.a == "cancel" then return 1 end
    local stack = Stackable(s.id)
    if stack == nil then return end
    return stack and (s.a == "buy" and 2 or 1) or (s.qty or 1)
end
local function PerPress() return tonumber(Settings().minPerPress) or 200 end
-- the profit a buy needs to be worth its clicks: { per unit (one by one), in all (stackable) }. What is resold is posted too,
-- what is disenchanted takes a click each, what a merchant buys is sold with one button
local function WorthClicks(id, use)
    if Stackable(id) == false then return PerPress() * (use == "vendor" and 1 or 2), 0 end
    return 0, PerPress() * (use == "vendor" and 2 or 3)
end

local BagCount
-- a post step waiting for items that come by mail (bought, or cancelled) is parked until they are in the bags
-- a post of items that come by mail (bought, or a cancelled auction) waits while none of them are in the bags;
-- with some in the bags it posts those and the rest waits
local function Parked(s) return s.a == "post" and s.mail and BagCount(s.id, s.var) == 0 end
-- the order a trip runs in: every buy first, then cancels, then posts of what is in the bags;
-- what came by mail is posted after one visit to the mailbox
local ORDER = { buy = 1, cancel = 2, post = 3 }
local function Current()
    local best
    for _, s in ipairs(Q().steps) do
        if not Parked(s) and (not best or (ORDER[s.a] or 9) < (ORDER[best.a] or 9)) then best = s end
    end
    return best
end
local function NumParked()
    local n = 0
    for _, s in ipairs(Q().steps) do if Parked(s) then n = n + 1 end end
    return n
end

---------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------
local function Tsm(src, id) if ns.HasTSM() and ns.TsmPrice then return ns.TsmPrice(src, id) end end

-- market value of an item and where it came from: TSM market / historical, else the median of the last scan
function ns.ValueOf(id)
    local v = Tsm("DBMarket", id) or Tsm("DBHistorical", id)
    if v then return v, "TSM" end
    local m = CraftAdvisorDB.market
    local it = m and m.latest and m.latest.items and m.latest.items[id]
    if it and (it.q or 0) >= 10 and (it.n or 0) >= 3 and it.med then return it.med, "scan" end
end

local function VendorSell(id) return select(11, GetItemInfo(id)) or 0 end
-- a resale buy needs an item that actually sells: TSM sale rate >= minSaleRate % and at least one sold a day
-- (no TSM sales data = not a snipe; disenchant and merchant buys don't depend on sales)
local function SellsWell(id)
    local st = CraftAdvisorDB.settings or {}
    if not ns.SalesOf then return false end
    local r, d = ns.SalesOf(id)
    return r and r >= (tonumber(st.minSaleRate) or 10) / 100 and (d or 0) >= (tonumber(st.minSoldDay) or 1), d
end
-- what this character already has for sale, saved for plan.ps1: chars[..].auctions = { t, items = { [id] = qty } }. Filled
-- when the server sends the list (asked for at every visit), and kept up to date by our own posts and cancels in between
local function Listed(id)
    local a = ns.charKey and ns.Char().auctions
    return a and time() - (a.t or 0) < 86400 and a.items[id] or 0
end
local function AddListed(id, n)
    local c = ns.Char()
    if not c.auctions or time() - (c.auctions.t or 0) >= 86400 then c.auctions = { t = time(), items = {} } end
    local items = c.auctions.items
    items[id] = math.max(0, (items[id] or 0) + n)
    if items[id] == 0 then items[id] = nil end
end
-- how many we hold to sell: in the bags or bought to resell (perhaps still in the mail), and listed
local function Holding(id) return math.max(BagCount(id), Q().resell[id] or 0) + Listed(id) end
local function CanDisenchant() return (IsPlayerSpell and IsPlayerSpell(DISENCHANT)) or (IsSpellKnown and IsSpellKnown(DISENCHANT)) or false end

-- lowest price an item may be posted at: cost basis + the AH cut, and never less than a merchant pays
local function Floor(id, given)
    local f = math.ceil(VendorSell(id) / (1 - AH_CUT))
    local c = Q().cost[id]
    if c and c.qty > 0 then f = math.max(f, math.ceil(c.paid / c.qty / (1 - AH_CUT)) + 1) end
    return math.max(f, given or 0)
end

---------------------------------------------------------------------------
-- Bags
---------------------------------------------------------------------------
local function IsBound(bag, slot)
    local info = C_Container and C_Container.GetContainerItemInfo and C_Container.GetContainerItemInfo(bag, slot)
    return info and info.isBound or false
end
local function SlotCount(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        return info and info.stackCount or 0
    end
    local _, count = GetContainerItemInfo(bag, slot)
    return count or 0
end
-- every bag slot holding the item: { {bag, slot, count, link}, ... }. With var only the ones with that ending ("" = none)
-- that can be sold (not soulbound)
local function Slots(id, var)
    local out = {}
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local link = GetSlotLink(bag, slot)
            if ns.ItemIDFromLink(link) == id and (var == nil or ((ns.EndingOf(link) or "") == var and not IsBound(bag, slot))) then
                table.insert(out, { bag, slot, SlotCount(bag, slot), link })
            end
        end
    end
    return out
end
BagCount = function(id, var)
    local n = 0
    for _, s in ipairs(Slots(id, var)) do n = n + s[3] end
    return n
end
ns.BagCount = BagCount
-- { [ending key] = count } of the sellable ones in the bags, "" = without an ending; and whether any has an ending
local function BagEndings(id)
    local out, any = {}, false
    for _, s in ipairs(Slots(id)) do
        if not IsBound(s[1], s[2]) then
            local key = ns.EndingOf(s[4]) or ""
            out[key] = (out[key] or 0) + s[3]
            if key ~= "" then any = true end
        end
    end
    return out, any
end

---------------------------------------------------------------------------
-- Live search of one item (not a protected call; paced, retried like LiveScan.lua)
-- cb(res, err): res = { commodity = bool, rows = { { unit, qty, auctionID?, ending? } } } of OTHER players' listings, cheapest first
---------------------------------------------------------------------------
local S = { cur = nil, lastSend = 0, backoff = 0 }
local ORDER = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0

local function Search(id, cb)
    local AH = C_AuctionHouse
    local c = { id = id, key = AH.MakeItemKey(id), started = GetTime(), tries = 0, gear = ns.IsGear(id) }
    -- gear: a normal search finds only the plain item. The sell search with level and suffix 0 finds every ending of it
    if c.gear then c.key.itemLevel, c.key.itemSuffix = 0, 0 end
    S.cur = c
    c.finish = function(res, err) if S.cur == c then S.cur = nil; cb(res, err) end end
    local function gate(fn)
        local function try()
            if S.cur ~= c then return end
            if not ns.ahOpen then return c.finish(nil, "AH closed") end
            local now = GetTime()
            if now - S.lastSend < SPACING or now < S.backoff or (AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady()) then
                return C_Timer.After(0.2, try)
            end
            S.lastSend = now
            local ok, err = pcall(fn)
            if not ok then c.finish(nil, tostring(err)) end
        end
        try()
    end
    c.send = function()
        if S.cur ~= c then return end
        c.turn = (c.turn or 0) + 1   -- timeouts of earlier sends don't count any more
        local turn = c.turn
        if not ns.ahOpen then return c.finish(nil, "AH closed") end
        -- the server ignores searches for an item whose key info isn't cached yet; asking starts the loading
        if not AH.GetItemKeyInfo(c.key) then
            if GetTime() - c.started > KEY_WAIT then return c.finish(nil, "no item info") end
            return C_Timer.After(0.2, c.send)
        end
        gate(function()
            if c.turn ~= turn then return end
            c.sent = true
            -- true: our own auctions get their own rows, so they never hide other players' at the same price
            local query = c.gear and not c.again and AH.SendSellSearchQuery or AH.SendSearchQuery
            query(c.key, { { sortOrder = ORDER, reverseSort = false } }, true)
            C_Timer.After(SEARCH_TIMEOUT, function() if S.cur == c and c.turn == turn and not c.got then c.retry() end end)
        end)
    end
    c.retry = function()
        c.tries = c.tries + 1
        if c.tries >= SEARCH_TRIES then return c.finish(nil, "no answer from the AH") end
        c.sent = false
        c.send()
    end
    c.send()
end

-- the AH dropped a message as "too fast" (often the search right after a purchase): wait 2 s, twice as long each time it
-- happens again (10 s at most), and send our search again at once instead of waiting for its timeout
local function OnDropped()
    S.drops = math.min((S.drops or 0) + 1, 4)
    S.backoff = GetTime() + math.min(10, 2 ^ S.drops)
    local c = S.cur
    if c and c.sent and not c.got then c.sent = false; c.send() end
end

local function OnSearchResults(isCommodity, ref)
    local c = S.cur
    if not (c and c.sent) then return end
    local AH = C_AuctionHouse
    local id = isCommodity and ref or (type(ref) == "table" and ref.itemID)
    if id ~= c.id then return end
    local has = AH.HasSearchResults(c.key)
    local full = isCommodity and AH.HasFullCommoditySearchResults(id) or (not isCommodity and AH.HasFullItemSearchResults(c.key))
    local n = (isCommodity and AH.GetNumCommoditySearchResults(id) or AH.GetNumItemSearchResults(c.key)) or 0
    if not has or (not full and n == 0) then return c.retry() end
    -- an empty list can come right after a purchase: look once more before saying there are none (gear: with the normal search)
    if not isCommodity and n == 0 and not c.again then
        c.again, c.sent = true, false
        return C_Timer.After(0.5, c.send)
    end
    local rows = {}
    for i = 1, n do
        if isCommodity then
            local r = AH.GetCommoditySearchResultInfo(id, i)
            if r and r.unitPrice and (r.quantity or 0) > 0 then
                local qty = r.quantity - (r.numOwnerItems or 0)   -- a price row can hold some of our own units
                if qty > 0 then table.insert(rows, { r.unitPrice, qty }) end
            end
        else
            -- non-commodity: a row is `quantity` identical auctions of one item each; buyoutAmount is the price of ONE, and
            -- auctionID is one of them (TSM reads it the same way). Rows without a buyout are bid-only
            local r = AH.GetItemSearchResultInfo(c.key, i)
            if r and r.buyoutAmount and r.buyoutAmount > 0 and (r.quantity or 0) > 0 and not r.containsOwnerItem then
                table.insert(rows, { r.buyoutAmount, r.quantity, r.auctionID, ns.EndingOf(r.itemLink) or "" })
            end
        end
    end
    table.sort(rows, function(x, y) return x[1] < y[1] end)
    c.got, S.drops = true, 0
    c.finish({ commodity = isCommodity, rows = rows })
end

-- the listings with one ending, and their unit prices
local function WithEnding(rows, var)
    local out, prices = {}, {}
    for _, r in ipairs(rows) do if r[4] == var then table.insert(out, r); for _ = 1, math.min(r[2], 50) do table.insert(prices, r[1]) end end end
    return out, prices
end
local function HasEndings(rows)
    for _, r in ipairs(rows) do if r[4] and r[4] ~= "" then return true end end
    return false
end

---------------------------------------------------------------------------
-- Executor state. UI reads T.phase / T.text / T.msg.
--   idle     nothing ready (press Next to (re)check the current step)
--   search   checking the current step on the AH
--   ready    an action is ready: Next does it
--   quote    commodity purchase started, waiting for the server's price
--   confirm  price OK: Next confirms the purchase
--   wait     action sent, waiting for the server
--   job      the undercut check is running
---------------------------------------------------------------------------
local T = { phase = "idle", text = "", msg = "", fn = nil, pending = nil }
ns.trade = T
ns.spent, ns.budget = 0, 0
local Refresh = function() if ns.TradeRefresh then pcall(ns.TradeRefresh) end end
local Prepare

local function Say(text, phase) T.text = text; T.phase = phase or T.phase; Refresh() end
local function Ready(text, fn) T.fn = fn; Say(text, "ready") end
local function Note(msg) T.msg = msg; print("|cff33ff99CraftAdvisor|r " .. msg); Refresh() end
local function PrepareSoon(delay) C_Timer.After(delay or 0.3, function() if T.phase ~= "job" then Prepare() end end) end

-- drop the current step with a reason and go on with the next one
local function Drop(step, why)
    Remove(step)
    Note(StepName(step) .. ": " .. why .. " - skipped.")
    PrepareSoon()
end

-- money the plan's own buy steps still need: nothing else may spend it, so the plan can always be completed
local function PlanReserved()
    local r = 0
    for _, s in ipairs(Q().steps) do
        if s.plan and s.a == "buy" and s.src == "plan" then r = r + (s.max or 0) * (s.qty or 0) end
    end
    return r
end
-- what a buy step may spend now. Plan buys: the plan's budget (checked against your gold by plan.ps1).
-- Buyouts a plan post needs: the plan budget minus what its later buys need. Everything else (deals):
-- the per-visit budget, minus what the plan needs.
local function BudgetLeft(step)
    local q = Q()
    if step and step.plan then
        local left = (q.planBudget or 0) - (q.planSpent or 0)
        if step.src ~= "plan" then left = left - PlanReserved() end
        return math.max(0, math.min(left, GetMoney()))
    end
    return math.max(0, math.min(ns.budget - ns.spent, GetMoney() - PlanReserved()))
end

-- an action ran out of time without a server answer: check the step again
local function ArmTimeout(p)
    C_Timer.After(ACTION_TIMEOUT, function()
        if T.pending == p then
            T.pending = nil
            Note("no confirmation from the server for " .. StepName(p.step) .. " - checking again")
            Prepare()
        end
    end)
end

local function Bought(step, n, paid)
    local q, id = Q(), step.id
    if step.plan then q.planSpent = (q.planSpent or 0) + paid else ns.spent = ns.spent + paid end
    local c = q.cost[id] or { qty = 0, paid = 0 }
    c.qty, c.paid = c.qty + n, c.paid + paid
    q.cost[id] = c
    local use = step.use or "keep"
    if use == "vendor" then q.vendor[id] = (q.vendor[id] or 0) + n
    elseif use == "de" then q.de[id] = (q.de[id] or 0) + n
    elseif use == "resell" then
        q.resell[id] = (q.resell[id] or 0) + n
        -- resell it: one post step per item, at the end of the queue
        local post
        for _, s in ipairs(q.steps) do if s.a == "post" and s.id == id and s.var == step.var and s.src == "resell" then post = s end end
        if post then post.qty, post.mail, post.t = post.qty + n, true, time()
        else table.insert(q.steps, { a = "post", id = id, var = step.var, qty = n, price = step.value, src = "resell", mail = true, t = time(),
            why = "resell (bought at " .. Money(paid / n) .. ")" }) end
    end
    step.qty = step.qty - n
    Note(string.format("bought %d x %s for %s.", n, StepName(step), Money(paid)))
    if step.qty <= 0 then Remove(step) end
end

---------------------------------------------------------------------------
-- Buying
---------------------------------------------------------------------------
local function PrepareBuy(s, res)
    local rows = res.rows
    if s.var then
        -- only listings with this very ending; and it must still pay at what the others ask now
        local prices
        rows, prices = WithEnding(rows, s.var)
        local value = s.use == "resell" and (ns.EndingValue(s.id, s.var, prices) or 0)
        if value and rows[1] and rows[1][1] >= value * (1 - AH_CUT) then return Drop(s, "no longer cheap for its ending") end
    elseif s.use == "resell" and HasEndings(rows) then
        return Drop(s, "its price depends on the ending (of the Bear, of the Whale...), and this step doesn't name one")
    end
    if res.commodity then
        local n, cost = 0, 0
        for _, r in ipairs(rows) do
            if r[1] > s.max then break end
            local take = math.min(r[2], s.qty - n)
            n, cost = n + take, cost + take * r[1]
            if n >= s.qty then break end
        end
        if n == 0 then return Drop(s, "none at or below " .. Money(s.max) .. " now (cheapest " .. (rows[1] and Money(rows[1][1]) or "none") .. ")") end
        if cost > BudgetLeft(s) then return Say("Over budget: " .. Money(cost) .. " needed, " .. Money(BudgetLeft(s)) .. " left. Skip it or raise the budget.", "idle") end
        Ready(string.format("BUY %d x %s, all at once: press, then confirm\nfor %s (%s each, max %s)", n, StepName(s), Money(cost), Money(cost / n), Money(s.max)), function()
            ns.LedgerTag(s.src, s.id, 30)
            T.pending = { kind = "quote", step = s, n = n }
            ArmTimeout(T.pending)
            C_AuctionHouse.StartCommoditiesPurchase(s.id, n)
            Say("Waiting for the server's price...", "quote")
        end)
    else
        local pick
        for _, r in ipairs(rows) do
            if r[1] > s.max then break end
            if r[3] then pick = r; break end   -- one auction per press; the next press searches again
        end
        if not pick then return Drop(s, "no listing at or below " .. Money(s.max) .. " now (cheapest " .. (rows[1] and Money(rows[1][1]) or "none") .. ")") end
        if pick[1] > BudgetLeft(s) then return Say("Over budget: " .. Money(pick[1]) .. " needed, " .. Money(BudgetLeft(s)) .. " left. Skip it or raise the budget.", "idle") end
        Ready(string.format("BUY %s%s\nfor %s (max %s)", StepName(s), s.qty > 1 and string.format(" (%d to go, one per press)", s.qty) or "", Money(pick[1]), Money(s.max)), function()
            ns.LedgerTag(s.src, s.id)
            T.pending = { kind = "itembuy", step = s, price = pick[1] }
            ArmTimeout(T.pending)
            C_AuctionHouse.PlaceBid(pick[3], pick[1])
            Say("Buying...", "wait")
        end)
    end
end

-- commodity purchase: the server quotes the real price before we confirm
local function OnQuote(unit, total)
    local p = T.pending
    if not (p and p.kind == "quote") then return end
    local s = p.step
    if (unit or 0) > s.max then
        T.pending = nil
        pcall(C_AuctionHouse.CancelCommoditiesPurchase)
        Note(string.format("%s: price went up to %s each (max %s) - not bought.", StepName(s), Money(unit), Money(s.max)))
        return PrepareSoon(1)
    end
    T.pending = { kind = "confirmwait", step = s, n = p.n, total = total }
    Ready(string.format("CONFIRM: buy %d x %s\nfor %s (%s each)", p.n, StepName(s), Money(total), Money(unit)), function()
        local c = T.pending
        if not (c and c.kind == "confirmwait") then return Prepare() end
        c.kind = "confirm"
        ArmTimeout(c)
        ns.LedgerTag(s.src, s.id)
        C_AuctionHouse.ConfirmCommoditiesPurchase(s.id, c.n)
        Say("Buying...", "wait")
    end)
    T.phase = "confirm"
end

---------------------------------------------------------------------------
-- Posting
---------------------------------------------------------------------------
local HOURS = { 2, 8, 24 }     -- what the game's posting times 1, 2, 3 mean
local MAX_DEPOSIT = 0.05      -- 24 h only while its deposit is at most this share of the price, else 8 h

-- how long to post, and the deposit for it. A deposit comes back when the item sells and is lost when it doesn't:
-- cheap ones get the full day, items with a big deposit (gear) only 8 h. calc(duration) asks the game for the deposit.
local function Duration(total, calc)
    local function Dep(d) local ok, v = pcall(calc, d); return ok and tonumber(v) or nil end
    local dur = math.max(1, math.min(3, math.floor(tonumber(Settings().postDuration) or 3)))
    local dep = Dep(dur)
    if dur == 3 and (not dep or dep > total * MAX_DEPOSIT) then dur = 2; dep = Dep(dur) end
    return dur, dep
end

-- a post at market sells only after everything listed below it. Units at less than half our price, when they are more
-- than a day of region sales: posting is pointless for now. Returns how many, or nil (also without TSM sales data).
local function CheapWall(id, rows, market)
    local _, perDay = SellsWell(id)
    if not perDay then return end
    local n = 0
    for _, r in ipairs(rows) do if r[1] * 2 < market then n = n + r[2] end end
    if n > math.max(1, math.floor(perDay)) then return n end
end

-- Other players' listings below the market price: one buy step that clears them all, or nil and why not.
-- Worth it when every one can be bought (gear: one item per auction), reselling them all still pays after the AH
-- cut at what buyers really pay (ns.ResaleValue: the market value, or the region sale average when lower), and the
-- whole cost fits the budget. What is bought is still posted at market.
local function ClearStep(id, rows, market, isCommodity, plan, var)
    local qty, cost, gain, top = 0, 0, 0, 0
    local real = var and market or ns.ResaleValue(id, market)   -- TSM's sale average is a blend of all endings
    for _, r in ipairs(rows) do
        if r[1] >= market then break end
        if not isCommodity and not r[3] then return nil, "some cannot be bought one by one", 0 end
        qty, cost, top = qty + r[2], cost + r[1] * r[2], r[1]
        gain = gain + (real * (1 - AH_CUT) - r[1]) * r[2]
    end
    if qty == 0 then return nil, nil, 0 end
    local step = { a = "buy", id = id, var = var, qty = qty, max = top, use = "resell", value = market, src = "clear", plan = plan,
        why = string.format("buy out %d below market %s (cost %s, resale gain %s)", qty, Money(market), Money(cost), Money(gain)) }
    if gain < 0 then return nil, string.format("reselling them %s would lose %s", real < market and "at the " .. Money(real) .. " buyers really pay" or "at market", Money(-gain)), qty end
    -- they must actually sell: no buyouts of slow sellers, nor of more than about a day of region sales
    local sells, perDay = SellsWell(id)
    if not sells then return nil, perDay and "it sells slowly (TSM sale rate / sold per day)" or "no TSM sales data for it", qty end
    local listed = Listed(id)
    if qty + listed > math.max(1, math.floor(perDay)) then
        return nil, string.format("%d%s is more than a day of sales (about %d)", qty, listed > 0 and string.format(" with your %d listed", listed) or "", math.floor(perDay)), qty
    end
    if cost > BudgetLeft(step) then return nil, string.format("buying them costs %s, only %s available", Money(cost), Money(BudgetLeft(step))), qty end
    return step, nil, qty
end

local function IndexOf(step)
    for i, s in ipairs(Q().steps) do if s == step then return i end end
end

-- a post step of gear that doesn't say which ending: one step per ending in the bags, each with its own price
local function SplitByEnding(s)
    local have, any = BagEndings(s.id)
    if not any then return false end
    local keys, left, at = {}, s.qty, IndexOf(s) or 1
    for key in pairs(have) do table.insert(keys, key) end
    table.sort(keys)
    Remove(s)
    for _, key in ipairs(keys) do
        local n = math.min(have[key], left)
        if n > 0 then
            table.insert(Q().steps, at, { a = "post", id = s.id, var = key, qty = n, floor = s.floor, src = s.src, plan = s.plan, clear = s.clear,
                why = "priced by its ending" })
            at, left = at + 1, left - n
        end
    end
    return true
end

local function PreparePost(s, res)
    if not s.var and not res.commodity and SplitByEnding(s) then return PrepareSoon(0) end
    local rows, prices = res.rows, nil
    if s.var then rows, prices = WithEnding(rows, s.var) end
    local inBags = BagCount(s.id, s.var)
    if inBags == 0 then return Drop(s, "not in your bags (bought or cancelled items arrive by mail)") end
    -- the price is the market: the plan's price, else TSM market value (else the scan median). Never undercut.
    -- gear with an ending: what others ask for that very ending, never the blended value of the item
    local market, asked
    if s.var then
        market, asked = ns.EndingValue(s.id, s.var, prices)
        if not market then return Drop(s, "too few listings with this ending to know its price: kept in your bags") end
        s.price = math.floor(market)
    else market = s.price or ns.ValueOf(s.id) end
    if not market then return Drop(s, "no market value known (TSM has none, and no scan median)") end
    market = math.floor(market)
    local floor = Floor(s.id, s.floor)
    if market < floor then return Drop(s, string.format("market %s is below your floor %s: kept", Money(market), Money(floor))) end
    local note = asked and string.format("\nothers ask %s, but that is over %sx its average sale price", Money(asked), ns.ENDING_MAX) or ""
    local clear, why, below = ClearStep(s.id, rows, market, res.commodity, s.plan, s.var)
    if clear and s.clear ~= false and (s.clears or 0) < 2 then
        s.clears = (s.clears or 0) + 1   -- at most twice per post: new cheap listings could otherwise keep it buying
        table.insert(Q().steps, IndexOf(s) or 1, clear)
        Note(string.format("%s: %d listed below market - buying them out first, then posting at %s.", StepName(s), below, Money(market)))
        return PrepareSoon(0)
    elseif below > 0 then
        local wall = not s.var and CheapWall(s.id, rows, market)
        if wall then
            return Drop(s, string.format("%d listed at less than half of market %s, more than a day of sales: kept in your bags for now", wall, Money(market)))
        end
        note = note .. string.format("\n%d listed below market by others; not bought out: %s.", below,
            s.clear == false and "the plan says not to" or (s.clears or 0) >= 2 and "already bought out twice" or why)
    end
    local price = market
    if res.commodity then
        local n = math.min(s.qty, inBags)
        local dur, dep = Duration(price * n, function(d) return C_AuctionHouse.CalculateCommodityDeposit(s.id, d, n) end)
        Ready(string.format("POST %d x %s\nat market %s each (%s total) for %d h, deposit %s%s", n, StepName(s), Money(price), Money(price * n),
            HOURS[dur], dep and Money(dep) or "?", note), function()
            local slot = Slots(s.id)[1]
            if not slot then return Prepare() end
            local loc = ItemLocation:CreateFromBagAndSlot(slot[1], slot[2])
            ns.LedgerTag("deposit", s.id)
            T.pending = { kind = "post", step = s, n = n, price = price }
            ArmTimeout(T.pending)
            C_AuctionHouse.PostCommodity(loc, dur, n, price)
            Say("Posting...", "wait")
        end)
    else
        -- gear and other non-commodities: one item per auction, one per press
        local at = Slots(s.id, s.var)[1]
        local dur, dep = Duration(price, function(d)
            return C_AuctionHouse.CalculateItemDeposit(ItemLocation:CreateFromBagAndSlot(at[1], at[2]), d, 1) end)
        Ready(string.format("POST %s\nat market %s for %d h, deposit %s%s", StepName(s), Money(price), HOURS[dur], dep and Money(dep) or "?", note), function()
            local slot = Slots(s.id, s.var)[1]
            if not slot then return Prepare() end
            local loc = ItemLocation:CreateFromBagAndSlot(slot[1], slot[2])
            ns.LedgerTag("deposit", s.id)
            T.pending = { kind = "post", step = s, n = 1, price = price }
            ArmTimeout(T.pending)
            C_AuctionHouse.PostItem(loc, dur, 1, nil, price)
            Say("Posting...", "wait")
        end)
    end
end

local function Posted()
    local p = T.pending
    if not (p and p.kind == "post") then return end
    T.pending = nil
    local s, q = p.step, Q()
    s.qty = s.qty - p.n
    AddListed(s.id, p.n)
    if q.resell[s.id] then q.resell[s.id] = math.max(0, q.resell[s.id] - p.n); if q.resell[s.id] == 0 then q.resell[s.id] = nil end end
    if s.qty <= 0 then Remove(s) end   -- otherwise the next check drops it when none are left in the bags
    Note(string.format("posted %d x %s at %s.", p.n, StepName(s), Money(p.price)))
    PrepareSoon(0.8)
end

---------------------------------------------------------------------------
-- Own auctions: cancelling undercut ones
---------------------------------------------------------------------------
-- active own auctions: { { auctionID, id, qty, unit, ending? } }
local function OwnAuctions()
    local out, AH = {}, C_AuctionHouse
    if not (AH and AH.GetNumOwnedAuctions) then return out end
    local active = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Active or 0
    for i = 1, (AH.GetNumOwnedAuctions() or 0) do
        local a = AH.GetOwnedAuctionInfo(i)
        if a and a.auctionID and (a.status == nil or a.status == active) and a.itemKey then
            table.insert(out, { a.auctionID, a.itemKey.itemID, a.quantity or 1, a.buyoutAmount,
                ns.EndingOf(a.itemLink) or ((a.itemKey.itemSuffix or 0) ~= 0 and "?" or nil) })
        end
    end
    return out
end

local function PrepareCancel(s)
    local target
    for _, a in ipairs(OwnAuctions()) do
        if (s.auction and a[1] == s.auction) or (not s.auction and a[2] == s.id) then target = a; break end
    end
    if not target then return Drop(s, "no active auction of yours to cancel (sold or expired?)") end
    Ready(string.format("CANCEL your %d x %s at %s\n%s\nThe deposit is lost; the item comes back by mail.", target[3], StepName(s),
        Money(target[4]), s.why or ""), function()
        T.pending = { kind = "cancel", step = s, auction = target[1], qty = target[3] }
        ArmTimeout(T.pending)
        C_AuctionHouse.CancelAuction(target[1])
        Say("Cancelling...", "wait")
    end)
end

local function Cancelled(auctionID)
    local p = T.pending
    if not (p and p.kind == "cancel" and p.auction == auctionID) then return end
    T.pending = nil
    local s = p.step
    s.qty = (s.qty or 1) - 1
    AddListed(s.id, -(p.qty or 1))
    if s.auction or s.qty <= 0 then Remove(s) end
    if s.repost ~= false then
        table.insert(Q().steps, { a = "post", id = s.id, var = s.var, qty = p.qty, price = s.price, floor = s.floor, src = "undercut", mail = true, t = time(),
            why = "repost after cancel" })
    end
    Note("cancelled " .. StepName(s) .. ".")
    PrepareSoon(0.8)
end

-- search every item of an active own auction. Someone cheaper than you and below market: buy them out if that
-- pays and fits the budget (your auction stays). Your own auction above market (> 5%): cancel it and repost at market.
function ns.CheckUndercuts()
    if not ns.ahOpen then return print("CraftAdvisor: open the auction house first") end
    if T.phase == "job" or ns.live.busy or ns.marketBusy then return print("CraftAdvisor: wait until the current check / scan is done") end
    local AH = C_AuctionHouse
    S.cur = nil
    Say("Reading your auctions...", "job")
    pcall(AH.QueryOwnedAuctions, {})
    C_Timer.After(2, function()
        local own, items = OwnAuctions(), {}
        local byItem = {}
        for _, a in ipairs(own) do
            local key = a[2] .. ":" .. (a[5] or "")   -- every ending on its own
            if not byItem[key] then byItem[key] = {}; table.insert(items, key) end
            table.insert(byItem[key], a)
        end
        if #items == 0 then Note("no active auctions of yours."); T.phase = "idle"; return Prepare() end
        local steps, cancels, clears, kept, i = Q().steps, 0, 0, 0, 0
        for j = #steps, 1, -1 do
            local st = steps[j]
            if (st.src == "undercut" and st.a == "cancel") or (st.src == "clear" and not st.plan and j > 1) then table.remove(steps, j) end
        end
        local function nextItem()
            i = i + 1
            local mine = byItem[items[i] or ""]
            if not mine or not ns.ahOpen then
                T.phase = "idle"
                Note(string.format("my auctions: %d buyout(s) of cheaper listings, %d above market to cancel and repost, %d left as they are.", clears, cancels, kept))
                return Prepare()
            end
            local id, var = mine[1][2], mine[1][5]
            Say(string.format("Checking your auctions %d/%d: %s", i, #items, ns.FullName(id, var)), "job")
            Search(id, function(res)
                local rows, prices = res and res.rows or {}, nil
                if var then rows, prices = WithEnding(rows, var) end
                local market
                if var then market = ns.EndingValue(id, var, prices) elseif not HasEndings(rows) then market = ns.ValueOf(id) end
                local low = rows[1] and rows[1][1]
                if res and market then
                    local myLow = nil
                    for _, a in ipairs(mine) do
                        local unit = a[4]
                        if unit and unit > market * 1.05 and unit * a[3] >= 10000 then
                            table.insert(steps, { a = "cancel", id = id, var = var, auction = a[1], qty = 1, price = math.floor(market), src = "undercut",
                                why = string.format("your price %s is above market %s: repost at market", Money(unit), Money(market)) })
                            cancels = cancels + 1
                        elseif unit then myLow = math.min(myLow or unit, unit) end
                    end
                    if myLow and low and low < myLow then
                        local clear = ClearStep(id, rows, math.min(myLow, math.floor(market)), res.commodity, false, var)
                        if clear then table.insert(steps, clear); clears = clears + 1 else kept = kept + 1 end
                    end
                end
                nextItem()
            end)
        end
        nextItem()
    end)
end

---------------------------------------------------------------------------
-- Deals in the last market scan: snipe / disenchant / below vendor price
---------------------------------------------------------------------------
local function Ladder(s)
    local out = {}
    for p, q in tostring(s or ""):gmatch("(%d+):(%d+)") do table.insert(out, { tonumber(p), tonumber(q) }) end
    return out
end

-- units listed below the market value, the ones a snipe would buy included. The ladder has only the 8 cheapest
-- prices: when all of them are below market, the units beyond it count as below market too
local function BelowMarket(it, ladder, market)
    local below, all, last = 0, 0, 0
    for _, t in ipairs(ladder) do
        all, last = all + t[2], t[1]
        if t[1] < market then below = below + t[2] end
    end
    if last < market and (it.q or 0) > all then below = below + it.q - all end
    return below
end

-- a new scan against an older plan: buys that no longer pay go, the others shrink to what is still listed.
-- Buys to keep stay (they are wanted for something else), and so does everything whose value isn't known now
local function CheckPlanBuys(scan)
    local q, gone = Q(), 0
    if (q.planMade or 0) >= (scan.time or 0) then return 0 end
    local T = ns.trade
    local current = Current()
    for j = #q.steps, 1, -1 do
        local s = q.steps[j]
        local busy = s == current and (T.phase == "quote" or T.phase == "confirm" or T.phase == "wait")
        if s.a == "buy" and s.src == "plan" and (s.use == "resell" or s.use == "vendor" or s.use == "de") and not busy then
            local it = scan.items[s.id]
            local ladder = Ladder(it and (s.var and it.v and it.v[s.var] or not s.var and it.ladder))
            local market = s.use == "resell" and (s.var and ns.EndingValue(s.id, s.var) or not s.var and ns.ValueOf(s.id)) or nil
            local net
            if s.use == "vendor" then net = select(11, GetItemInfo(s.id))
            elseif s.use == "de" then net = Tsm("Destroy", s.id); net = net and net * (1 - AH_CUT)
            elseif market then net = (s.var and market or ns.ResaleValue(s.id, market)) * (1 - AH_CUT) end
            local each, all = WorthClicks(s.id, s.use)
            local listed, n, profit = 0, 0, 0
            for _, t in ipairs(ladder) do
                if t[1] > s.max then break end
                listed = listed + t[2]
                if net and net - t[1] > 0 and net - t[1] >= each then
                    local take = math.min(t[2], s.qty - n)
                    n, profit = n + take, profit + take * (net - t[1])
                end
            end
            -- all of the 8 cheapest prices saved are within the limit: more may be listed than we know
            local more = ladder[1] and ladder[#ladder][1] <= s.max
            local why
            if listed == 0 then why = "none listed at or below " .. Money(s.max) .. " any more"
            elseif net and (n == 0 or (profit < all and not more)) then why = "it no longer pays"
            elseif market and not s.var then
                local ok, perDay = SellsWell(s.id)
                local day = ok and math.max(1, math.floor(perDay))
                local room = day and day - Holding(s.id)
                if day and BelowMarket(it, ladder, market) > day then why = "too many are listed below market now"
                elseif room and room <= 0 then why = "you already have " .. Holding(s.id) .. " to sell, about a day of sales or more"
                elseif room and room < s.qty then s.qty, n = room, math.min(n, room) end
            end
            if why then
                if s == current then S.cur, T.fn, T.phase = nil, nil, "idle" end
                table.remove(q.steps, j); gone = gone + 1
                print("|cff33ff99CraftAdvisor|r old plan step removed: buy " .. s.qty .. " x " .. StepName(s) .. " - " .. why .. ".")
            elseif net and not more and n < s.qty then
                s.qty, s.why = n, "resell: " .. n .. " still listed cheap enough, profit about " .. Money(profit)
                if s.use ~= "resell" then s.why = n .. " still listed cheap enough, profit about " .. Money(profit) end
                if s == current then S.cur, T.fn, T.phase = nil, nil, "idle" end
            end
        end
    end
    return gone
end

local DEAL = { snipe = true, de = true, vendor = true, ending = true }   -- the kinds of deal (step.src)

function ns.FindDeals(quiet)
    local m = CraftAdvisorDB.market
    local scan = m and m.latest
    if not (scan and scan.items) then return print("CraftAdvisor: no market scan yet - press Scan market at the AH first") end
    local st = Settings()
    local minProfit, vendorMin = tonumber(st.minProfit) or 500, tonumber(st.vendorMinProfit) or 50
    local minRoi = (tonumber(st.minRoi) or 15) / 100
    local snipePct, maxUnit = (tonumber(st.snipePct) or 70) / 100, tonumber(st.maxBuyUnit) or 0
    local canDE = CanDisenchant()
    local deals = {}
    for id, it in pairs(scan.items) do
        local name, _, quality, _, _, _, _, _, _, _, sellPrice, classID = GetItemInfo(id)
        if name then
            local value = ns.ValueOf(id)
            local real = ns.ResaleValue(id, value)
            -- green gear may have random endings: the scan says so (it.v); a scan made before addon 1.11.0 doesn't know
            local blended = it.v ~= nil or (not scan.ends and quality == 2 and (classID == 2 or classID == 4))
            local de = canDE and (classID == 2 or classID == 4) and quality and quality >= 2 and quality <= 4 and Tsm("Destroy", id)
            -- profit per unit of each use at price p (nil = not a deal for that use)
            local uses = {
                vendor = sellPrice and sellPrice > 0 and function(p) return sellPrice - p end,
                de = de and function(p) return de * (1 - AH_CUT) - p end,
                -- (gear with random endings is no snipe at the blended price: see EndingDeals below)
                snipe = value and not blended and SellsWell(id) and function(p) return p <= real * snipePct and real * (1 - AH_CUT) - p end,
            }
            -- each use on its own: every cheap tier that pays for that use, then the best use that clears its threshold
            local best
            for use, f in pairs(uses) do
                if f then
                    local a = { use = use, qty = 0, profit = 0, max = 0, cost = 0 }
                    local each, all = WorthClicks(id, use)
                    -- a resale buy takes no more than about a day of region sales: the rest would sit unsold
                    -- and what we already hold counts too, or every scan would buy another day's worth
                    local cap = use == "snipe" and math.max(1, math.floor(select(2, SellsWell(id)) or 1)) or nil
                    local room = cap and cap - Holding(id)
                    local ladder = Ladder(it.ladder)
                    for _, t in ipairs(ladder) do
                        local p, qty = t[1], t[2]
                        if maxUnit > 0 and p > maxUnit then break end
                        if room then if a.qty >= room then break end; qty = math.min(qty, room - a.qty) end
                        local pu = f(p)
                        if not pu or pu <= 0 or pu < each then break end   -- tiers are cheapest first: the rest pay even less
                        a.qty, a.profit, a.max, a.cost = a.qty + qty, a.profit + pu * qty, p, a.cost + p * qty
                    end
                    local enough = use == "vendor" and a.profit >= vendorMin or (a.profit >= minProfit and a.profit >= a.cost * minRoi)
                    if a.profit < all then enough = false end   -- not worth the clicking
                    -- posted at market (never undercut), it sells only after everything that stays listed below market:
                    -- more than a day of sales there = not a snipe
                    if cap and a.qty > 0 and BelowMarket(it, ladder, value) > cap then enough = false end
                    if a.qty > 0 and enough and (not best or a.profit > best.profit) then best = a end
                end
            end
            if best then
                local use = best.use
                local why = use == "vendor" and ("merchant pays " .. Money(sellPrice))
                    or use == "de" and ("disenchants to about " .. Money(de))
                    or ("market " .. Money(value))
                table.insert(deals, { a = "buy", id = id, qty = best.qty, max = best.max, src = use, use = use == "snipe" and "resell" or use,
                    value = value, profit = best.profit, cost = best.cost, why = why .. ", profit about " .. Money(best.profit) })
            end
        end
    end
    local good = ns.EndingDeals(scan, minProfit, minRoi, SellsWell)
    scan.endingDeals = good   -- plan.ps1 reads them
    for _, d in ipairs(good) do if d.profit >= d.qty * 2 * PerPress() then table.insert(deals, d) end end
    CheckPlanBuys(scan)
    local steps = Q().steps
    -- what the plan buys already is not bought a second time
    for j = #deals, 1, -1 do
        for _, s in ipairs(steps) do
            if s.plan and s.a == "buy" and s.id == deals[j].id and s.var == deals[j].var then table.remove(deals, j); break end
        end
    end
    for j = #steps, 1, -1 do
        local s = steps[j]
        -- the old deals go (the scan is newer); the first one stays only while it is being bought right now
        local busy = j == 1 and ns.trade and ns.trade.phase ~= "idle"
        if s.a == "buy" and DEAL[s.src] and not busy then table.remove(steps, j) end
    end
    local kept = steps[1]
    if kept and kept.a == "buy" then
        for j = #deals, 1, -1 do if deals[j].id == kept.id and deals[j].var == kept.var and deals[j].src == kept.src then table.remove(deals, j) end end
    end
    -- the most profitable use of the gold: every kind of deal competes, best profit per gold spent first,
    -- taken while the budget lasts (a deal that doesn't fit is passed over for smaller ones)
    table.sort(deals, function(x, y) return x.profit / math.max(1, x.cost) > y.profit / math.max(1, y.cost) end)
    local left, limit, queued, profit = BudgetLeft(), tonumber(st.maxDeals) or 100, 0, 0
    for _, d in ipairs(deals) do
        if queued >= limit then break end
        if d.cost <= left then
            table.insert(steps, d)
            left, queued, profit = left - d.cost, queued + 1, profit + d.profit
        end
    end
    if not quiet or #deals > 0 then
        Note(string.format("deals in the scan of %s: %d found, %d queued for %s, profit about %s%s.", ns.AgoText(scan.time), #deals, queued,
            Money(BudgetLeft() - left), Money(profit), canDE and "" or " (no Disenchant on this character: disenchant deals off)"))
    end
    if T.phase == "idle" then Prepare() end
end

-- items bought to resell, plus enchanting mats in the bags: one post step each
function ns.QueueResell()
    local q, have, added = Q(), {}, 0
    for _, s in ipairs(q.steps) do if s.a == "post" then have[s.id] = true end end
    local want = {}
    for id, n in pairs(q.resell) do if n > 0 then want[id] = true end end
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local id = ns.ItemIDFromLink(GetSlotLink(bag, slot))
            if id and ENCHANT_MATS[id] then want[id] = true end
        end
    end
    for id in pairs(want) do
        local n = BagCount(id)
        if n > 0 and not have[id] then
            table.insert(q.steps, { a = "post", id = id, qty = n, price = ns.ValueOf(id), src = "resell", why = "resell" })
            added = added + 1
        end
    end
    Note(added .. " item(s) queued to post.")
    if T.phase == "idle" then Prepare() end
end

---------------------------------------------------------------------------
-- The plan Claude wrote (Plan.lua)
---------------------------------------------------------------------------
local function ImportPlan()
    local p = CraftAdvisorPlan
    if type(p) ~= "table" or type(p.steps) ~= "table" or not p.made then return end
    local q = Q()
    if q.planMade == p.made then return end
    -- the plan replaces the old plan and the deals found in game: it already weighed them against everything else
    for j = #q.steps, 1, -1 do
        local s = q.steps[j]
        if s.plan or (s.a == "buy" and DEAL[s.src]) then table.remove(q.steps, j) end
    end
    local added, pos = 0, 1
    for _, st in ipairs(p.steps) do
        local a, id, qty = st.a, tonumber(st.id), tonumber(st.qty) or 1
        local ok = id and qty > 0 and ((a == "buy" and tonumber(st.max)) or a == "post" or a == "cancel")
        if a == "vendor" and id and qty > 0 then   -- not an AH step: the merchant button sells it
            q.vendor[id] = (q.vendor[id] or 0) + qty
            added = added + 1
        elseif ok then
            table.insert(q.steps, pos, { a = a, id = id, var = type(st.var) == "string" and st.var or nil, qty = qty, max = tonumber(st.max), price = tonumber(st.price), floor = tonumber(st.floor),
                use = st.use or (a == "buy" and "keep" or nil), value = tonumber(st.value), src = "plan", plan = true,
                clear = st.clear, why = st.why })
            pos, added = pos + 1, added + 1
        end
    end
    q.planMade = p.made
    q.planBudget, q.planSpent = tonumber(p.budget) or 0, 0
    print(string.format("|cff33ff99CraftAdvisor|r plan from %s loaded: %d step(s), budget %s%s.", date("%d.%m %H:%M", p.made), added,
        Money(q.planBudget), p.note and (" - " .. p.note) or ""))
    if q.planBudget > GetMoney() then print("|cffff4444CraftAdvisor|r you have less gold than the plan was made for - it may not complete.") end
end

---------------------------------------------------------------------------
-- Next / Skip / Clear
---------------------------------------------------------------------------
Prepare = function()
    T.fn = nil
    if T.phase == "job" then return end
    local s = Current()
    if not s then
        local parked = NumParked()
        if parked > 0 then return Say(string.format("Buys done. Go to the mailbox and press Collect all, then come back and press Next: %d post(s) wait for those items.", parked), "idle") end
        return Say("Queue empty. Scan market (and TSM), Save + Reload, then ask Claude for a plan.", "idle")
    end
    if not ns.ahOpen then return Say("Open the auction house.", "idle") end
    if ns.live.busy or ns.marketBusy then return Say("Wait: a scan is running. Press Next when it is done.", "idle") end
    if s.a == "cancel" then
        pcall(C_AuctionHouse.QueryOwnedAuctions, {})
        Say("Reading your auctions...", "search")
        return C_Timer.After(1.5, function() if Current() == s then PrepareCancel(s) end end)
    end
    if s.a == "post" and BagCount(s.id, s.var) == 0 then return Drop(s, "not in your bags (bought or cancelled items arrive by mail)") end
    Say("Checking " .. StepName(s) .. " on the AH...", "search")
    Search(s.id, function(res, err)
        if Current() ~= s then return end
        if not res then return Say("Search failed (" .. tostring(err) .. "). Next: try again, Skip: drop it.", "idle") end
        local ok, e = pcall(s.a == "buy" and PrepareBuy or PreparePost, s, res)
        if not ok then Say("Error: " .. tostring(e), "idle") end
    end)
end
ns.TradePrepare = function() if T.phase ~= "job" then Prepare() end end

-- the ONLY place a protected AH call is made: directly inside the user's click / key press
function ns.TradeNext()
    if not ns.ahOpen then return print("CraftAdvisor: open the auction house first") end
    if (T.phase == "ready" or T.phase == "confirm") and T.fn then
        local fn = T.fn
        T.fn = nil
        local ok, err = pcall(fn)
        if not ok then T.pending = nil; Say("Error: " .. tostring(err) .. "\nNext: check again.", "idle") end
    elseif T.phase == "search" or T.phase == "wait" or T.phase == "quote" or T.phase == "job" then
        print("CraftAdvisor: wait - " .. (T.text or ""):gsub("\n", " "))
    else
        Prepare()
    end
end
function CraftAdvisor_TradeNext() ns.TradeNext() end   -- key binding (Bindings.xml)
BINDING_HEADER_CRAFTADVISOR = "CraftAdvisor"
BINDING_NAME_CRAFTADVISOR_NEXT = "Trade queue: next action (at the AH)"
_G["BINDING_NAME_CLICK CraftAdvisorDEButton:LeftButton"] = "Disenchant the next item bought for it"

function ns.TradeSkip()
    local s = Current()
    if not s then return end
    if T.pending and T.pending.kind == "confirmwait" then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
    T.pending, S.cur = nil, nil
    Remove(s)
    T.phase = "idle"
    Prepare()
end

StaticPopupDialogs["CRAFTADVISOR_CLEAR"] = {
    text = "CraftAdvisor: remove every step from the trade queue?",
    button1 = YES or "Yes", button2 = NO or "No",
    OnAccept = function() Q().steps = {}; T.pending, S.cur = nil, nil; T.phase = "idle"; Prepare() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}
function ns.TradeClear() StaticPopup_Show("CRAFTADVISOR_CLEAR") end

---------------------------------------------------------------------------
-- At a merchant: sell grey junk and what is marked for the vendor (bought below what a merchant pays, or a
-- merchant pays more than the AH would after its cut). Only profitable sales. Not an AH action: one click sells them all.
---------------------------------------------------------------------------
local function VendorPlan()   -- { {bag, slot, id, count} } of what the merchant button sells now
    local q, out, left = Q(), {}, {}
    for id, n in pairs(q.vendor) do left[id] = n end
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local id = ns.ItemIDFromLink(GetSlotLink(bag, slot))
            if id then
                local n = SlotCount(bag, slot)
                local _, _, quality, _, _, _, _, _, _, _, sell = GetItemInfo(id)
                if quality == 0 and (sell or 0) > 0 then
                    table.insert(out, { bag, slot, id, n })   -- grey junk: always worth selling
                elseif left[id] and left[id] > 0 and n <= left[id] and (sell or 0) > 0 then
                    -- never a stack bigger than what is marked: the rest may be the player's own
                    table.insert(out, { bag, slot, id, n }); left[id] = left[id] - n
                end
            end
        end
    end
    return out
end

function ns.SellToVendor()
    local q, sold, gold = Q(), 0, 0
    for _, e in ipairs(VendorPlan()) do
        UseSlot(e[1], e[2])
        if q.vendor[e[3]] then
            q.vendor[e[3]] = q.vendor[e[3]] - e[4]
            if q.vendor[e[3]] <= 0 then q.vendor[e[3]] = nil end
        end
        sold, gold = sold + e[4], gold + e[4] * VendorSell(e[3])
    end
    print(string.format("|cff33ff99CraftAdvisor|r sold %d item(s) to the merchant for about %s.", sold, Money(gold)))
end
ns.SellVendorFlips = ns.SellToVendor

local function VendorValueInBags()
    local gold = 0
    for _, e in ipairs(VendorPlan()) do gold = gold + e[4] * VendorSell(e[3]) end
    return gold
end

---------------------------------------------------------------------------
-- At the mailbox: take the gold and items of every mail (AH sales, purchases, cancelled / expired auctions).
-- Cash-on-delivery mails are never taken (they cost gold). Not an AH action: one click, then paced like Postal.
---------------------------------------------------------------------------
local mail = { busy = false }
local function FreeSlots()
    local n = 0
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        local free = (C_Container and C_Container.GetContainerNumFreeSlots or GetContainerNumFreeSlots)(bag)
        n = n + (free or 0)
    end
    return n
end
function ns.CollectMail()
    if mail.busy then mail.busy = false; return end   -- the button doubles as Stop
    mail.busy, mail.gold, mail.items, mail.skipped = true, 0, 0, 0
    local i = (GetInboxNumItems() or 0)
    local startMoney = GetMoney()
    local function step()
        if not mail.busy or not mail.open then mail.busy = false; return end
        if i < 1 then
            mail.busy = false; Q().mailVisit = time()
            print(string.format("|cff33ff99CraftAdvisor|r mail collected: %s gold, %d item(s)%s.", Money(GetMoney() - startMoney), mail.items,
                mail.skipped > 0 and string.format(", %d cash-on-delivery mail(s) left alone", mail.skipped) or ""))
            return Refresh()
        end
        local _, _, _, _, money, cod, _, itemCount = GetInboxHeaderInfo(i)
        if (cod or 0) > 0 then mail.skipped = mail.skipped + 1; i = i - 1; return C_Timer.After(0, step) end
        if (itemCount or 0) > 0 and FreeSlots() == 0 then
            mail.busy = false
            print("|cffff4444CraftAdvisor|r bags full - sell to a merchant or post, then press Collect all again.")
            return
        end
        if (money or 0) > 0 or (itemCount or 0) > 0 then
            mail.items = mail.items + (itemCount or 0)
            if AutoLootMailItem then AutoLootMailItem(i)
            else
                if (money or 0) > 0 then TakeInboxMoney(i) end
                for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do if GetInboxItemLink(i, a) then TakeInboxItem(i, a); break end end
            end
        end
        i = i - 1
        C_Timer.After(0.6, step)   -- the server needs a moment per mail
    end
    step()
end

---------------------------------------------------------------------------
-- Disenchanting what was bought for it: a secure button, one cast per click
---------------------------------------------------------------------------
local function NextToDisenchant()
    for id, left in pairs(Q().de) do
        if left > 0 then
            local slot = Slots(id)[1]
            if slot then return id, slot end
        end
    end
end

local deTarget, deBefore
local function SetupDisenchantButton(parent)
    local b = CreateFrame("Button", "CraftAdvisorDEButton", parent, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    b:SetSize(272, 22)
    b:RegisterForClicks("AnyUp")
    -- the game's secure button casts Disenchant and then targets the bag slot, and it touches the item ONLY
    -- while a spell is waiting for an item target (so a failed cast never uses or equips it)
    b:SetAttribute("type", "spell")
    b:SetAttribute("spell", DISENCHANT)
    -- the target is set just before the click (only outside combat: secure attributes are locked in combat)
    b:SetScript("PreClick", function(self)
        if InCombatLockdown() then return end
        local id, slot = NextToDisenchant()
        deTarget, deBefore = id, id and BagCount(id)
        self:SetAttribute("target-bag", slot and slot[1] or nil)
        self:SetAttribute("target-slot", slot and slot[2] or nil)
    end)
    return b
end

---------------------------------------------------------------------------
-- What the auction house window (AHFrame.lua) shows and calls
---------------------------------------------------------------------------
ns.StepName = StepName
ns.ItemName, ns.TradeCurrent, ns.TradeParked, ns.OwnAuctions = Name, Current, Parked, OwnAuctions
ns.NextToDisenchant, ns.CanDisenchant, ns.SetupDisenchantButton = NextToDisenchant, CanDisenchant, SetupDisenchantButton
function ns.BudgetLeft() return BudgetLeft() end
function ns.PlanLeft()   -- gold the plan may still spend; 0 when it has no buys left
    local q = Q()
    return PlanReserved() > 0 and math.max(0, (q.planBudget or 0) - (q.planSpent or 0)) or 0
end

---------------------------------------------------------------------------
-- Buttons at the merchant and the mailbox
---------------------------------------------------------------------------
local function PanelButton(parent, text, w, onClick, tip)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    if tip then
        b:SetScript("OnEnter", function(self) GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:AddLine(text); GameTooltip:AddLine(tip, 1, 1, 1, true); GameTooltip:Show() end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    return b
end

local merchantBtn, mailBtn
local function ShowMerchantButton()
    if not MerchantFrame then return end
    if not merchantBtn then
        merchantBtn = PanelButton(MerchantFrame, "Sell junk + vendor items", 180, function() ns.SellToVendor(); merchantBtn:Hide() end,
            "Sells grey junk, items bought on the AH below what a merchant pays, and items a merchant pays more for than the AH. Only profitable sales.")
        merchantBtn:SetPoint("TOPRIGHT", MerchantFrame, "BOTTOMRIGHT", 0, -2)
    end
    local gold = VendorValueInBags()
    if gold > 0 then merchantBtn:SetText("Sell junk + vendor items (" .. Money(gold) .. ")"); merchantBtn:Show() else merchantBtn:Hide() end
end
local function ShowMailButton()
    if not MailFrame then return end
    if not mailBtn then
        mailBtn = PanelButton(MailFrame, "Collect all", 120, function() ns.CollectMail() end,
            "Takes the gold and items of every mail: AH sales, purchases, cancelled and expired auctions. Cash-on-delivery mail is left alone. Click again to stop.")
        mailBtn:SetPoint("TOPRIGHT", MailFrame, "BOTTOMRIGHT", 0, -2)
    end
    mailBtn:Show()
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
ns.On("PLAYER_LOGIN", function() pcall(ImportPlan) end)
ns.On("AUCTION_HOUSE_SHOW", function()
    local st = Settings()
    ns.spent = 0
    ns.budget = (tonumber(st.budget) or 0) > 0 and tonumber(st.budget) or math.floor(GetMoney() * (tonumber(st.budgetPct) or 25) / 100)
    T.msg = ""
    T.phase = "idle"
    C_Timer.After(0.5, Prepare)
end)
-- our auctions: asked for at every visit, so deals and plans know what is listed already. A long list comes in parts
local ownedSeen = 0
ns.On("AUCTION_HOUSE_SHOW", function()
    ownedSeen = 0
    C_Timer.After(1, function() if ns.ahOpen then pcall(C_AuctionHouse.QueryOwnedAuctions, {}) end end)
end)
ns.On("OWNED_AUCTIONS_UPDATED", function()
    local AH = C_AuctionHouse
    local n = AH.GetNumOwnedAuctions and AH.GetNumOwnedAuctions() or 0
    if ns.ahOpen and n > ownedSeen and AH.HasFullOwnedAuctionResults and AH.RequestMoreOwnedAuctions and not AH.HasFullOwnedAuctionResults() then
        ownedSeen = n
        C_Timer.After(1, function() if ns.ahOpen then pcall(AH.RequestMoreOwnedAuctions) end end)
    end
    local items = {}
    for _, a in ipairs(OwnAuctions()) do items[a[2]] = (items[a[2]] or 0) + a[3] end
    ns.Char().auctions = { t = time(), items = items }
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
    T.pending, T.fn, S.cur = nil, nil, nil
    T.phase = "idle"
end)
for _, e in ipairs({ "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if S.cur then pcall(OnSearchResults, true, arg1) end end)
end
for _, e in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if S.cur then pcall(OnSearchResults, false, arg1) end end)
end
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", OnDropped)
ns.On("COMMODITY_PRICE_UPDATED", function(_, unit, total) pcall(OnQuote, unit, total) end)
ns.On("COMMODITY_PRICE_UNAVAILABLE", function()
    if T.pending and (T.pending.kind == "quote" or T.pending.kind == "confirmwait") then T.pending = nil; Note("the AH could not quote a price - checking again"); PrepareSoon(1) end
end)
ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
    local p = T.pending
    if p and p.kind == "confirm" then T.pending = nil; Bought(p.step, p.n, p.total or 0); PrepareSoon(0.8) end
end)
ns.On("COMMODITY_PURCHASE_FAILED", function()
    local p = T.pending
    if p and (p.kind == "confirm" or p.kind == "quote") then T.pending = nil; Note("purchase failed (someone was faster?) - checking again"); PrepareSoon(1) end
end)
-- gear buyouts: the money leaving is the confirmation (Ledger.lua calls this for every money change)
function ns.OnMoneyRecorded(e)
    local p = T.pending
    if p and p.kind == "itembuy" and e.d < 0 and -e.d >= p.price * 0.99 then
        T.pending = nil
        Bought(p.step, 1, -e.d)
        PrepareSoon(0.8)
    end
    Refresh()
end
ns.On("AUCTION_HOUSE_AUCTION_CREATED", function() pcall(Posted) end)
ns.On("AUCTION_CANCELED", function(_, auctionID) pcall(Cancelled, auctionID) end)
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(_, unit, _)
    -- arg2 is the cast GUID; the spell ID is the 3rd argument, which the dispatcher doesn't pass: check the target instead
    -- (bought items may still be in the mailbox, so count down by what left the bags, never set it to the bag count)
    if unit == "player" and deTarget then
        local id, before = deTarget, deBefore
        C_Timer.After(0.5, function()
            local q = Q()
            if q.de[id] and before and BagCount(id) < before then
                q.de[id] = q.de[id] - (before - BagCount(id))
                if q.de[id] <= 0 then q.de[id] = nil end
                deTarget, deBefore = nil, nil
            end
            Refresh()
        end)
    end
end)
ns.On("MERCHANT_SHOW", function() pcall(ShowMerchantButton) end)
ns.On("MAIL_SHOW", function() mail.open = true; pcall(ShowMailButton) end)
ns.On("MAIL_CLOSED", function() mail.open, mail.busy = false, false; Q().mailVisit = time(); Refresh(); if mailBtn then mailBtn:Hide() end end)
ns.On("MERCHANT_CLOSED", function() if merchantBtn then merchantBtn:Hide() end end)
ns.On("BAG_UPDATE_DELAYED", Refresh)
