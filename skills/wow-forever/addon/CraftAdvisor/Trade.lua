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
local LIST_ROWS = 8

local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
local UseSlot = (C_Container and C_Container.UseContainerItem) or UseContainerItem

-- enchanting materials of the original game (dusts, essences, shards, Nexus Crystal): "Post resale items" includes them
local ENCHANT_MATS = {}
for _, id in ipairs({ 10940, 11083, 11137, 11176, 16204, 10938, 10939, 10998, 11082, 11134, 11135, 11174, 11175, 16202, 16203,
    10978, 11084, 11138, 11139, 11177, 11178, 14343, 14344, 20725 }) do ENCHANT_MATS[id] = true end

local function Money(c) return ns.Money(c and math.floor(c + 0.5)) end
local function Name(id) return (GetItemInfo(id)) or ("item " .. tostring(id)) end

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
local BagCount
-- a post step waiting for items that come by mail (bought, or cancelled) is parked until they are in the bags
-- a post of items that come by mail (bought, or a cancelled auction) waits while none of them are in the bags;
-- with some in the bags it posts those and the rest waits
local function Parked(s) return s.a == "post" and s.mail and BagCount(s.id) == 0 end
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
local function SlotCount(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        return info and info.stackCount or 0
    end
    local _, count = GetContainerItemInfo(bag, slot)
    return count or 0
end
-- every bag slot holding the item: { {bag, slot, count}, ... }
local function Slots(id)
    local out = {}
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, (GetNumSlots(bag) or 0) do
            if ns.ItemIDFromLink(GetSlotLink(bag, slot)) == id then table.insert(out, { bag, slot, SlotCount(bag, slot) }) end
        end
    end
    return out
end
BagCount = function(id)
    local n = 0
    for _, s in ipairs(Slots(id)) do n = n + s[3] end
    return n
end

---------------------------------------------------------------------------
-- Live search of one item (not a protected call; paced, retried like LiveScan.lua)
-- cb(res, err): res = { commodity = bool, rows = { { unit, qty, auctionID? } } } of OTHER players' listings, cheapest first
---------------------------------------------------------------------------
local S = { cur = nil, lastSend = 0, backoff = 0 }
local ORDER = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0

local function Search(id, cb)
    local AH = C_AuctionHouse
    local c = { id = id, key = AH.MakeItemKey(id), started = GetTime(), tries = 0 }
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
        if not ns.ahOpen then return c.finish(nil, "AH closed") end
        -- the server ignores searches for an item whose key info isn't cached yet; asking starts the loading
        if not AH.GetItemKeyInfo(c.key) then
            if GetTime() - c.started > KEY_WAIT then return c.finish(nil, "no item info") end
            return C_Timer.After(0.2, c.send)
        end
        gate(function()
            c.sent = true
            local try = c.tries
            AH.SendSearchQuery(c.key, { { sortOrder = ORDER, reverseSort = false } }, false)
            C_Timer.After(SEARCH_TIMEOUT, function() if S.cur == c and c.tries == try and not c.got then c.retry() end end)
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
    local rows = {}
    for i = 1, n do
        if isCommodity then
            local r = AH.GetCommoditySearchResultInfo(id, i)
            if r and r.unitPrice and (r.quantity or 0) > 0 then
                local qty = r.quantity - (r.numOwnerItems or 0)   -- a price row can hold some of our own units
                if qty > 0 then table.insert(rows, { r.unitPrice, qty }) end
            end
        else
            -- non-commodity: buyoutAmount is per unit (see LiveScan.lua); rows without a buyout are bid-only
            local r = AH.GetItemSearchResultInfo(c.key, i)
            if r and r.buyoutAmount and r.buyoutAmount > 0 and (r.quantity or 0) > 0 and not r.containsOwnerItem then
                table.insert(rows, { r.buyoutAmount, r.quantity, r.auctionID })
            end
        end
    end
    table.sort(rows, function(x, y) return x[1] < y[1] end)
    c.got = true
    c.finish({ commodity = isCommodity, rows = rows })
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
    Note(Name(step.id) .. ": " .. why .. " - skipped.")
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
            Note("no confirmation from the server for " .. Name(p.step.id) .. " - checking again")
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
        for _, s in ipairs(q.steps) do if s.a == "post" and s.id == id and s.src == "resell" then post = s end end
        if post then post.qty, post.mail, post.t = post.qty + n, true, time()
        else table.insert(q.steps, { a = "post", id = id, qty = n, price = step.value, src = "resell", mail = true, t = time(),
            why = "resell (bought at " .. Money(paid / n) .. ")" }) end
    end
    step.qty = step.qty - n
    Note(string.format("bought %d x %s for %s.", n, Name(id), Money(paid)))
    if step.qty <= 0 then Remove(step) end
end

---------------------------------------------------------------------------
-- Buying
---------------------------------------------------------------------------
local function PrepareBuy(s, res)
    local rows = res.rows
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
        Ready(string.format("BUY %d x %s\nfor %s (%s each, max %s)", n, Name(s.id), Money(cost), Money(cost / n), Money(s.max)), function()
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
            if r[2] == 1 and r[3] then pick = r; break end   -- one item per auction (gear); stacks of gear-type items are skipped
        end
        if not pick then return Drop(s, "no single listing at or below " .. Money(s.max) .. " now (cheapest " .. (rows[1] and Money(rows[1][1]) or "none") .. ")") end
        if pick[1] > BudgetLeft(s) then return Say("Over budget: " .. Money(pick[1]) .. " needed, " .. Money(BudgetLeft(s)) .. " left. Skip it or raise the budget.", "idle") end
        Ready(string.format("BUY %s\nfor %s (max %s)", Name(s.id), Money(pick[1]), Money(s.max)), function()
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
        Note(string.format("%s: price went up to %s each (max %s) - not bought.", Name(s.id), Money(unit), Money(s.max)))
        return PrepareSoon(1)
    end
    T.pending = { kind = "confirmwait", step = s, n = p.n, total = total }
    Ready(string.format("CONFIRM: buy %d x %s\nfor %s (%s each)", p.n, Name(s.id), Money(total), Money(unit)), function()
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
local function Duration() local d = tonumber(Settings().postDuration) or 2; return math.max(1, math.min(3, d)) end

-- Other players' listings below the market price: one buy step that clears them all, or nil and why not.
-- Worth it when every one can be bought (gear: one item per auction), reselling them all still pays after the AH
-- cut at what buyers really pay (ns.ResaleValue: the market value, or the region sale average when lower), and the
-- whole cost fits the budget. What is bought is still posted at market.
local function ClearStep(id, rows, market, isCommodity, plan)
    local qty, cost, gain, top = 0, 0, 0, 0
    local real = ns.ResaleValue(id, market)
    for _, r in ipairs(rows) do
        if r[1] >= market then break end
        if not isCommodity and (r[2] ~= 1 or not r[3]) then return nil, "some are stacks that cannot be bought one by one", 0 end
        qty, cost, top = qty + r[2], cost + r[1] * r[2], r[1]
        gain = gain + (real * (1 - AH_CUT) - r[1]) * r[2]
    end
    if qty == 0 then return nil, nil, 0 end
    local step = { a = "buy", id = id, qty = qty, max = top, use = "resell", value = market, src = "clear", plan = plan,
        why = string.format("buy out %d below market %s (cost %s, resale gain %s)", qty, Money(market), Money(cost), Money(gain)) }
    if gain < 0 then return nil, string.format("reselling them %s would lose %s", real < market and "at the " .. Money(real) .. " buyers really pay" or "at market", Money(-gain)), qty end
    -- they must actually sell: no buyouts of slow sellers, nor of more than about a day of region sales
    local sells, perDay = SellsWell(id)
    if not sells then return nil, perDay and "it sells slowly (TSM sale rate / sold per day)" or "no TSM sales data for it", qty end
    if qty > math.max(1, math.floor(perDay)) then return nil, string.format("%d is more than a day of sales (about %d)", qty, math.floor(perDay)), qty end
    if cost > BudgetLeft(step) then return nil, string.format("buying them costs %s, only %s available", Money(cost), Money(BudgetLeft(step))), qty end
    return step, nil, qty
end

local function IndexOf(step)
    for i, s in ipairs(Q().steps) do if s == step then return i end end
end

local function PreparePost(s, res)
    local inBags = BagCount(s.id)
    if inBags == 0 then return Drop(s, "not in your bags (bought or cancelled items arrive by mail)") end
    -- the price is the market: the plan's price, else TSM market value (else the scan median). Never undercut.
    local market = s.price or ns.ValueOf(s.id)
    if not market then return Drop(s, "no market value known (TSM has none, and no scan median)") end
    market = math.floor(market)
    local floor = Floor(s.id, s.floor)
    if market < floor then return Drop(s, string.format("market %s is below your floor %s: kept", Money(market), Money(floor))) end
    local note = ""
    local clear, why, below = ClearStep(s.id, res.rows, market, res.commodity, s.plan)
    if clear and s.clear ~= false and (s.clears or 0) < 2 then
        s.clears = (s.clears or 0) + 1   -- at most twice per post: new cheap listings could otherwise keep it buying
        table.insert(Q().steps, IndexOf(s) or 1, clear)
        Note(string.format("%s: %d listed below market - buying them out first, then posting at %s.", Name(s.id), below, Money(market)))
        return PrepareSoon(0)
    elseif below > 0 then
        note = string.format("\n%d listed below market by others; not bought out: %s.", below,
            s.clear == false and "the plan says not to" or (s.clears or 0) >= 2 and "already bought out twice" or why)
    end
    local price = market
    local dur = Duration()
    if res.commodity then
        local n = math.min(s.qty, inBags)
        local okD, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, s.id, dur, n)
        Ready(string.format("POST %d x %s\nat market %s each (%s total, deposit %s)%s", n, Name(s.id), Money(price), Money(price * n),
            okD and Money(dep) or "?", note), function()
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
        Ready(string.format("POST %s\nat market %s%s", Name(s.id), Money(price), note), function()
            local slot = Slots(s.id)[1]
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
    if q.resell[s.id] then q.resell[s.id] = math.max(0, q.resell[s.id] - p.n); if q.resell[s.id] == 0 then q.resell[s.id] = nil end end
    if s.qty <= 0 then Remove(s) end   -- otherwise the next check drops it when none are left in the bags
    Note(string.format("posted %d x %s at %s.", p.n, Name(s.id), Money(p.price)))
    PrepareSoon(0.8)
end

---------------------------------------------------------------------------
-- Own auctions: cancelling undercut ones
---------------------------------------------------------------------------
-- active own auctions: { { auctionID, id, qty, unit } }
local function OwnAuctions()
    local out, AH = {}, C_AuctionHouse
    if not (AH and AH.GetNumOwnedAuctions) then return out end
    local active = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Active or 0
    for i = 1, (AH.GetNumOwnedAuctions() or 0) do
        local a = AH.GetOwnedAuctionInfo(i)
        if a and a.auctionID and (a.status == nil or a.status == active) and a.itemKey then
            table.insert(out, { a.auctionID, a.itemKey.itemID, a.quantity or 1, a.buyoutAmount })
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
    Ready(string.format("CANCEL your %d x %s at %s\n%s\nThe deposit is lost; the item comes back by mail.", target[3], Name(s.id),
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
    if s.auction or s.qty <= 0 then Remove(s) end
    if s.repost ~= false then
        table.insert(Q().steps, { a = "post", id = s.id, qty = p.qty, price = s.price, floor = s.floor, src = "undercut", mail = true, t = time(),
            why = "repost after cancel" })
    end
    Note("cancelled " .. Name(s.id) .. ".")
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
            if not byItem[a[2]] then byItem[a[2]] = {}; table.insert(items, a[2]) end
            table.insert(byItem[a[2]], a)
        end
        if #items == 0 then Note("no active auctions of yours."); T.phase = "idle"; return Prepare() end
        local steps, cancels, clears, kept, i = Q().steps, 0, 0, 0, 0
        for j = #steps, 1, -1 do
            local st = steps[j]
            if (st.src == "undercut" and st.a == "cancel") or (st.src == "clear" and not st.plan and j > 1) then table.remove(steps, j) end
        end
        local function nextItem()
            i = i + 1
            local id = items[i]
            if not id or not ns.ahOpen then
                T.phase = "idle"
                Note(string.format("my auctions: %d buyout(s) of cheaper listings, %d above market to cancel and repost, %d left as they are.", clears, cancels, kept))
                return Prepare()
            end
            Say(string.format("Checking your auctions %d/%d: %s", i, #items, Name(id)), "job")
            Search(id, function(res)
                local market = ns.ValueOf(id)
                local low = res and res.rows[1] and res.rows[1][1]
                if res and market then
                    local myLow = nil
                    for _, a in ipairs(byItem[id]) do
                        local unit = a[4]
                        if unit and unit > market * 1.05 and unit * a[3] >= 10000 then
                            table.insert(steps, { a = "cancel", id = id, auction = a[1], qty = 1, price = math.floor(market), src = "undercut",
                                why = string.format("your price %s is above market %s: repost at market", Money(unit), Money(market)) })
                            cancels = cancels + 1
                        elseif unit then myLow = math.min(myLow or unit, unit) end
                    end
                    if myLow and low and low < myLow then
                        local clear = ClearStep(id, res.rows, math.min(myLow, math.floor(market)), res.commodity, false)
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
            local de = canDE and (classID == 2 or classID == 4) and quality and quality >= 2 and quality <= 4 and Tsm("Destroy", id)
            -- profit per unit of each use at price p (nil = not a deal for that use)
            local uses = {
                vendor = sellPrice and sellPrice > 0 and function(p) return sellPrice - p end,
                de = de and function(p) return de * (1 - AH_CUT) - p end,
                snipe = value and SellsWell(id) and function(p) return p <= real * snipePct and real * (1 - AH_CUT) - p end,
            }
            -- each use on its own: every cheap tier that pays for that use, then the best use that clears its threshold
            local best
            for use, f in pairs(uses) do
                if f then
                    local a = { use = use, qty = 0, profit = 0, max = 0, cost = 0 }
                    -- a resale buy takes no more than about a day of region sales: the rest would sit unsold
                    local cap = use == "snipe" and math.max(1, math.floor(select(2, SellsWell(id)) or 1)) or nil
                    local ladder = Ladder(it.ladder)
                    for _, t in ipairs(ladder) do
                        local p, qty = t[1], t[2]
                        if maxUnit > 0 and p > maxUnit then break end
                        if cap then if a.qty >= cap then break end; qty = math.min(qty, cap - a.qty) end
                        local pu = f(p)
                        if not pu or pu <= 0 then break end   -- tiers are cheapest first: the rest pay even less
                        a.qty, a.profit, a.max, a.cost = a.qty + qty, a.profit + pu * qty, p, a.cost + p * qty
                    end
                    local enough = use == "vendor" and a.profit >= vendorMin or (a.profit >= minProfit and a.profit >= a.cost * minRoi)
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
    local steps = Q().steps
    for j = #steps, 1, -1 do
        local s = steps[j]
        -- the old deals go (the scan is newer); the first one stays only while it is being bought right now
        local busy = j == 1 and ns.trade and ns.trade.phase ~= "idle"
        if s.a == "buy" and (s.src == "snipe" or s.src == "de" or s.src == "vendor") and not busy then table.remove(steps, j) end
    end
    local kept = steps[1]
    if kept and kept.a == "buy" then
        for j = #deals, 1, -1 do if deals[j].id == kept.id and deals[j].src == kept.src then table.remove(deals, j) end end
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
        if s.plan or (s.a == "buy" and (s.src == "snipe" or s.src == "de" or s.src == "vendor")) then table.remove(q.steps, j) end
    end
    local added, pos = 0, 1
    for _, st in ipairs(p.steps) do
        local a, id, qty = st.a, tonumber(st.id), tonumber(st.qty) or 1
        local ok = id and qty > 0 and ((a == "buy" and tonumber(st.max)) or a == "post" or a == "cancel")
        if a == "vendor" and id and qty > 0 then   -- not an AH step: the merchant button sells it
            q.vendor[id] = (q.vendor[id] or 0) + qty
            added = added + 1
        elseif ok then
            table.insert(q.steps, pos, { a = a, id = id, qty = qty, max = tonumber(st.max), price = tonumber(st.price), floor = tonumber(st.floor),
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
    if s.a == "post" and BagCount(s.id) == 0 then return Drop(s, "not in your bags (bought or cancelled items arrive by mail)") end
    Say("Checking " .. Name(s.id) .. " on the AH...", "search")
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
-- The panel next to the auction house window
---------------------------------------------------------------------------
local panel
local STEP_LABEL = { buy = "Buy", post = "Post", cancel = "Cancel" }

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

local function CreatePanel()
    local p = CreateFrame("Frame", "CraftAdvisorTradePanel", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    p:SetSize(300, 496)
    if p.SetBackdrop then
        p:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 24, insets = { left = 6, right = 6, top = 6, bottom = 6 } })
    end
    p:SetFrameStrata("HIGH")
    p:SetMovable(true); p:EnableMouse(true); p:RegisterForDrag("LeftButton")
    p:SetScript("OnDragStart", p.StartMoving); p:SetScript("OnDragStop", p.StopMovingOrSizing)

    local title = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -12)
    title:SetText("CraftAdvisor Trade")
    p.gold = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.gold:SetPoint("TOPLEFT", 14, -30); p.gold:SetWidth(272); p.gold:SetJustifyH("LEFT")

    p.action = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.action:SetPoint("TOPLEFT", 14, -62); p.action:SetWidth(272); p.action:SetHeight(64)
    p.action:SetJustifyH("LEFT"); p.action:SetJustifyV("TOP")

    p.next = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
    p.next:SetSize(200, 36); p.next:SetPoint("TOPLEFT", 14, -130)
    p.next:SetText("Next"); p.next:SetScript("OnClick", function() ns.TradeNext() end)
    p.skip = PanelButton(p, "Skip", 66, function() ns.TradeSkip() end, "Drop this step and go to the next one.")
    p.skip:SetHeight(36); p.skip:SetPoint("LEFT", p.next, "RIGHT", 6, 0)

    p.msg = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    p.msg:SetPoint("TOPLEFT", 14, -172); p.msg:SetWidth(272); p.msg:SetJustifyH("LEFT")

    local deals = PanelButton(p, "Find deals", 133, function() ns.FindDeals() end,
        "Snipes, disenchant buys and below-vendor items in your last market scan (Scan market first). TSM values when TSM has them.")
    deals:SetPoint("TOPLEFT", 14, -194)
    local under = PanelButton(p, "Check my auctions", 133, function() ns.CheckUndercuts() end,
        "Searches each item you have listed. Cheaper listings below market are bought out when reselling them pays and it fits the budget; " ..
        "your auctions priced above market are cancelled and reposted at market. Nothing is ever undercut.")
    under:SetPoint("LEFT", deals, "RIGHT", 6, 0)
    local resell = PanelButton(p, "Post resale items", 133, function() ns.QueueResell() end,
        "Queues a post for everything you bought to resell, and for enchanting materials in your bags.")
    resell:SetPoint("TOPLEFT", deals, "BOTTOMLEFT", 0, -4)
    local clear = PanelButton(p, "Clear queue", 133, function() ns.TradeClear() end, "Removes every step.")
    clear:SetPoint("LEFT", resell, "RIGHT", 6, 0)

    p.de = SetupDisenchantButton(p)
    p.de:SetPoint("TOPLEFT", resell, "BOTTOMLEFT", 0, -4)
    -- the whole loop from this panel: scan, then save for Claude
    local scan = PanelButton(p, "Scan market", 133, function() if ns.RequestMarketScan then ns.RequestMarketScan() end end,
        "Full auction house scan (the server allows one every 15 min). Deals are found when it finishes. Run your TSM scan too.")
    scan:SetPoint("TOPLEFT", p.de, "BOTTOMLEFT", 0, -4)
    local save = PanelButton(p, "Save + Reload", 133, function() if ns.SaveAndReload then ns.SaveAndReload() else ReloadUI() end end,
        "Writes everything to disk so Claude can read it, then reloads. Then ask Claude for a plan.")
    save:SetPoint("LEFT", scan, "RIGHT", 6, 0)

    local hdr = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hdr:SetPoint("TOPLEFT", 14, -302); hdr:SetText("Queue")
    p.rows = {}
    for i = 1, LIST_ROWS do
        local r = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r:SetPoint("TOPLEFT", 14, -304 - i * 18); r:SetWidth(272); r:SetJustifyH("LEFT"); r:SetWordWrap(false)
        p.rows[i] = r
    end
    p.more = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    p.more:SetPoint("TOPLEFT", 14, -308 - (LIST_ROWS + 1) * 18)
    return p
end

local function StepLine(s)
    local what = s.a == "buy" and string.format("%d x %s  max %s", s.qty, Name(s.id), Money(s.max))
        or s.a == "post" and string.format("%d x %s%s", s.qty, Name(s.id), s.price and ("  ~" .. Money(s.price)) or "")
        or Name(s.id)
    return string.format("|cffffd100%s|r [%s] %s%s", STEP_LABEL[s.a] or s.a, s.src or "?", what, Parked(s) and " |cffaaaaaa(in mail)|r" or "")
end

function ns.TradeRefresh()
    if not (panel and panel:IsShown()) then return end
    local inc, out = ns.GoldToday()
    local q = Q()
    local planLeft = (q.planBudget or 0) - (q.planSpent or 0)
    panel.gold:SetText(string.format("Gold %s   deals budget %s%s\nToday: +%s / -%s  (net %s%s)", Money(GetMoney()), Money(BudgetLeft()),
        PlanReserved() > 0 and ("   plan " .. Money(math.max(0, planLeft))) or "",
        Money(inc), Money(out), inc - out < 0 and "-" or "", Money(math.abs(inc - out))))
    local s = Current()
    panel.action:SetText((s and s.why and T.phase ~= "job") and (T.text .. "\n|cffaaaaaa" .. s.why .. "|r") or T.text)
    local can = (T.phase == "ready" or T.phase == "confirm") and T.fn ~= nil
    panel.next:SetText(T.phase == "confirm" and "Confirm" or can and "Next: do it" or "Next")
    panel.msg:SetText(T.msg or "")
    local steps = Q().steps
    for i = 1, LIST_ROWS do panel.rows[i]:SetText(steps[i] and StepLine(steps[i]) or "") end
    panel.more:SetText(#steps > LIST_ROWS and string.format("... and %d more", #steps - LIST_ROWS) or "")
    if not InCombatLockdown() then
        local id = NextToDisenchant()
        if id and CanDisenchant() then panel.de:SetText("Disenchant " .. Name(id)); panel.de:Show() else panel.de:Hide() end
    end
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
    if not panel then panel = CreatePanel() end
    panel:ClearAllPoints()
    if AuctionHouseFrame then panel:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0) else panel:SetPoint("RIGHT", -40, 0) end
    local st = Settings()
    ns.spent = 0
    ns.budget = (tonumber(st.budget) or 0) > 0 and tonumber(st.budget) or math.floor(GetMoney() * (tonumber(st.budgetPct) or 25) / 100)
    T.msg = ""
    panel:Show()
    T.phase = "idle"
    C_Timer.After(0.5, Prepare)
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
    if panel then panel:Hide() end
    T.pending, T.fn, S.cur = nil, nil, nil
    T.phase = "idle"
end)
for _, e in ipairs({ "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if S.cur then pcall(OnSearchResults, true, arg1) end end)
end
for _, e in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED" }) do
    ns.On(e, function(_, arg1) if S.cur then pcall(OnSearchResults, false, arg1) end end)
end
ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", function() S.backoff = GetTime() + 10 end)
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
