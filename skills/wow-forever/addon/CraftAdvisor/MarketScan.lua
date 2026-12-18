-- CraftAdvisor: market scan, our own reading of the whole auction house.
-- Forever uses the modern AH: C_AuctionHouse.ReplicateItems() returns every
-- listing at once (server limit: once per 15 min). We read the replicate list
-- only after our own request ("Scan market" button / /ca scan), never on its own.
-- Per item we store depth (listings, quantity, sellers count) and price
-- points; seller names are stored only with the "Save seller names" setting.
-- The addon keeps only the last few scans (market.latest + market.older);
-- the skill's scripts archive every scan into separate files after a Reload,
-- so history lives outside the game and this file stays small.
local _, ns = ...
local Market = ns.Market

local MAX_ITEM_SELLERS = 10      -- per item: the biggest sellers kept by name

-- number of scans held in the file now (latest + older)
function ns.ScansHeld()
    local m = CraftAdvisorDB.market
    if not (m and m.latest) then return 0 end
    return 1 + #(m.older or {})
end

-- price at which `share` of the total quantity is reached (prices sorted asc)
local function QtyPercentile(list, total, share)
    local need, acc = total * share, 0
    for _, e in ipairs(list) do
        acc = acc + e[2]
        if acc >= need then return e[1] end
    end
    return list[#list] and list[#list][1]
end

-- price points of one item from its listings { {unitPrice, qty}, ... } (sorted here, cheapest first):
-- total qty, min, p25, median (by quantity) and the ladder "price:qty,..." of the first 8 distinct prices.
-- Also used by LiveScan.lua.
function ns.PriceStats(list)
    table.sort(list, function(x, y) return x[1] < y[1] end)
    local total = 0
    for _, e in ipairs(list) do total = total + e[2] end
    local ladder, levels, lastP = {}, 0, nil
    for _, e in ipairs(list) do
        local p = math.floor(e[1] + 0.5)
        if p == lastP then
            ladder[levels][2] = ladder[levels][2] + e[2]
        else
            if levels >= 8 then break end
            levels = levels + 1
            ladder[levels] = { p, e[2] }
            lastP = p
        end
    end
    local parts = {}
    for i, l in ipairs(ladder) do parts[i] = l[1] .. ":" .. l[2] end
    return {
        q = total,
        min = math.floor(list[1][1] + 0.5),
        p25 = math.floor(QtyPercentile(list, total, 0.25) + 0.5),
        med = math.floor(QtyPercentile(list, total, 0.5) + 0.5),
        ladder = table.concat(parts, ","),
    }
end

-- ends: how many gear listings there were and for how many the ending could be read
local function FinishMarket(acc, numListings, startedAt, ends)
    local m = Market()
    local items, now = {}, time()
    local itemCount = 0
    local track = ns.TrackSellers()
    local bySeller = {}   -- name -> { listings, qty, value, items }
    for id, a in pairs(acc) do
        local st = ns.PriceStats(a.p)
        local sellers = 0
        local sellerList = {}
        for name, s in pairs(a.s) do
            sellers = sellers + 1
            if track then
                table.insert(sellerList, { name, s.q, s.min, s.n })
                local g = bySeller[name]
                if not g then g = { listings = 0, qty = 0, value = 0, items = 0 }; bySeller[name] = g end
                g.listings = g.listings + s.n; g.qty = g.qty + s.q; g.value = g.value + s.v; g.items = g.items + 1
            end
        end
        local sellerStr
        if track and #sellerList > 0 then
            table.sort(sellerList, function(x, y) return x[2] > y[2] end)
            local parts = {}
            for i = 1, math.min(MAX_ITEM_SELLERS, #sellerList) do
                local s = sellerList[i]
                parts[i] = string.format("%s:%d:%d:%d", s[1], s[2], math.floor(s[3] + 0.5), s[4])
            end
            sellerStr = table.concat(parts, ",")
        end
        st.name, st.n, st.s = a.name, #a.p, sellers
        local varied = false
        for key in pairs(a.v or {}) do if key ~= "" then varied = true end end
        if varied then   -- gear with random endings: the prices of each ending (Endings.lua)
            st.v = {}
            for key, list in pairs(a.v) do st.v[key] = ns.PriceStats(list).ladder end
        end
        st.sellers = sellerStr   -- "name:qty:minUnitPrice:listings,..." (only with seller tracking)
        items[id] = st
        itemCount = itemCount + 1
    end
    -- the previous scan moves to market.older (oldest first) until the buffer is full;
    -- the scripts archive each scan by its time, so a scan dropped here after a Reload is not lost
    local older = m.older or {}
    if m.latest then table.insert(older, m.latest) end
    while #older > ns.ScansToKeep() - 1 do table.remove(older, 1) end
    m.older = (#older > 0) and older or nil
    m.latest = { time = now, listings = numListings, itemCount = itemCount, seconds = now - startedAt, items = items,
                 sellers = track and bySeller or nil, by = ns.replicateBy, ends = ends }
    pcall(ns.LearnEndings, items)
    ns.marketBusy = false
    print(string.format("|cff33ff99CraftAdvisor|r market scan saved: %d listings, %d items. Gear endings read: %d of %d.", numListings, itemCount,
        ends.read, ends.gear))
    if ns.FindDeals then pcall(ns.FindDeals, true) end   -- Trade.lua: queue the deals in this scan
    StaticPopup_Show("CRAFTADVISOR_SAVE")
end

-- REPLICATE_ITEM_LIST_UPDATE fires many times for one full scan (again each time the client loads
-- info for more items), so read the list only once per ReplicateItems() request of ours
-- (hooked below), like Auctionator does. Otherwise the same 400k listings are re-read in a loop.
local replicatePending = false
-- who asked for the full scan: other addons stamp their request time just before calling ReplicateItems
local function AuctionatorReplicateTime()
    local st = type(Auctionator) == "table" and type(Auctionator.SavedState) == "table" and Auctionator.SavedState
    return st and tonumber(st.TimeOfLastReplicateScan) or 0
end
local function BlackthornesReplicateTime()   -- Blackthornes Tradeskills (its "Auto Scan" runs one on every AH visit)
    return type(BlackthornesTSDB) == "table" and tonumber(BlackthornesTSDB.lastReplicateRequest) or 0
end
local function HookReplicate()
    if C_AuctionHouse and C_AuctionHouse.ReplicateItems then
        hooksecurefunc(C_AuctionHouse, "ReplicateItems", function()
            -- read only full scans asked for by our "Scan market" button / /ca scan; ones other addons
            -- start by themselves (Auctionator, Blackthornes "Auto Scan" on every AH visit) are ignored
            if not ns.scanRequested then return end
            replicatePending = true
            ns.replicateBy = "CraftAdvisor"
        end)
    end
end

local function ReadReplicate()
    if ns.marketBusy or not replicatePending then return end
    local AH = C_AuctionHouse
    local n = AH and AH.GetNumReplicateItems and AH.GetNumReplicateItems() or 0
    if n == 0 then   -- keep waiting for the real data
        if ns.scanRequested then print("CraftAdvisor: the server answered the full-scan request with an empty list.") end
        return
    end
    replicatePending = false
    ns.marketBusy = true
    ns.marketProgress = 0
    ns.scanRequested = false
    print(string.format("|cff33ff99CraftAdvisor|r reading %d auction listings (full scan asked for by %s)...", n, ns.replicateBy or "?"))
    local acc, idx, startedAt = {}, 0, time()
    local ends, missed, me = { gear = 0, read = 0 }, {}, UnitName("player")
    -- the ending of one gear listing; false = the game hasn't loaded this item yet
    local function ReadEnding(e)
        local link = AH.GetReplicateItemLink and AH.GetReplicateItemLink(e[1])
        if not link or ns.ItemIDFromLink(link) ~= e[2] then return false end
        ends.read = ends.read + 1
        local a, key = acc[e[2]], ns.EndingOf(link) or ""
        a.v = a.v or {}
        a.v[key] = a.v[key] or {}
        table.insert(a.v[key], { e[3], e[4] })
        return true
    end
    -- listings whose item wasn't loaded: ask for it and read them again, a few times
    local function ReadMissed(pass)
        if not ns.ahOpen then
            ns.marketBusy = false
            return print("|cffff4444CraftAdvisor|r AH closed during market scan - not saved. Keep the AH open until it finishes.")
        end
        local left, asked = {}, {}
        for _, e in ipairs(missed) do
            if not ReadEnding(e) then
                table.insert(left, e)
                if not asked[e[2]] and C_Item and C_Item.RequestLoadItemDataByID then asked[e[2]] = true; C_Item.RequestLoadItemDataByID(e[2]) end
            end
        end
        missed = left
        if #missed == 0 or pass >= 6 then return FinishMarket(acc, n, startedAt, ends) end
        C_Timer.After(1, function() ReadMissed(pass + 1) end)
    end
    local ticker
    ticker = C_Timer.NewTicker(0, function()
        if not ns.ahOpen then
            ticker:Cancel(); ns.marketBusy = false
            print("|cffff4444CraftAdvisor|r AH closed during market scan - not saved. Keep the AH open until it finishes.")
            return
        end
        local last = math.min(idx + 1000, n) - 1
        for i = idx, last do
            -- name, texture, count, quality, usable, level, levelType, minBid, minIncrement,
            -- buyout, bid, highBidder, bidderFullName, owner, ownerFullName, saleStatus, itemID, hasAllInfo
            local name, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, itemID = AH.GetReplicateItemInfo(i)
            if itemID and buyout and buyout > 0 and count and count > 0 then
                local a = acc[itemID]
                if not a then a = { p = {}, s = {} }; acc[itemID] = a end
                local unit = buyout / count
                table.insert(a.p, { unit, count })
                if owner and owner ~= "" then
                    local s = a.s[owner]
                    if not s then s = { q = 0, n = 0, v = 0, min = unit }; a.s[owner] = s end
                    s.q, s.n, s.v = s.q + count, s.n + 1, s.v + buyout
                    if unit < s.min then s.min = unit end
                end
                if name and not a.name then a.name = name end
                if ns.IsGear(itemID) and owner ~= me then
                    ends.gear = ends.gear + 1
                    local e = { i, itemID, unit, count }
                    if not ReadEnding(e) then table.insert(missed, e) end
                end
            end
        end
        idx = last + 1
        ns.marketProgress = idx / n
        if idx >= n then
            ticker:Cancel()
            ReadMissed(1)
        end
    end)
end

-- The server allows one full scan per 15 min, counted from the REQUEST (like Auctionator does), and
-- a request made too early may itself restart that timer. So count from the newest of: our last
-- request, our last finished scan, and Auctionator's last full-scan request.
local SCAN_LIMIT = 15 * 60
ns.SCAN_WAIT = 120   -- seconds to wait for the server's answer (also the progress bar's scale in UI.lua)
local function LastScanRequest()
    local m = CraftAdvisorDB.market or {}
    -- the limit is per player, whichever addon asked: other addons' requests count too
    return math.max(tonumber(m.lastRequest) or 0, (m.latest and tonumber(m.latest.time)) or 0,
        AuctionatorReplicateTime(), BlackthornesReplicateTime())
end

function ns.MarketCooldown()
    local left = SCAN_LIMIT - (time() - LastScanRequest())
    return left > 0 and left or 0
end

function ns.RequestMarketScan()
    if not ns.ahOpen then return print("CraftAdvisor: open the auction house first") end
    if ns.marketBusy then return print("CraftAdvisor: market scan already running") end
    if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
        return print("CraftAdvisor: this client has no full-scan API")
    end
    local left = SCAN_LIMIT - (time() - LastScanRequest())
    if left > 0 then
        print(string.format("CraftAdvisor: the last full-scan request was under 15 min ago - the server will likely send nothing. Next try in %d:%02d.", math.floor(left / 60), left % 60))
    end
    local m = Market()
    m.lastRequest = time()
    ns.scanRequested = true
    ns.scanRequestedAt = time()
    C_AuctionHouse.ReplicateItems()
    print("|cff33ff99CraftAdvisor|r full AH scan requested - keep the AH open (usually under a minute)...")
    C_Timer.After(ns.SCAN_WAIT, function()
        if ns.scanRequested and not ns.marketBusy then
            ns.scanRequested = false
            print("|cffff4444CraftAdvisor|r no scan data from the server in 2 min (15-min limit?). If it still arrives while the AH is open, it is read anyway. Next try after 15 min.")
        end
    end)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
ns.On("PLAYER_LOGIN", function() pcall(HookReplicate) end)
-- ns.ahOpen is set here and read by LiveScan.lua (whose AUCTION_HOUSE_CLOSED handler runs after this one) and UI.lua
ns.On("AUCTION_HOUSE_SHOW", function() ns.ahOpen = true end)
ns.On("AUCTION_HOUSE_CLOSED", function() ns.ahOpen = false end)
ns.On("REPLICATE_ITEM_LIST_UPDATE", function()
    -- our requested scan only; read once, shortly after the first event (see ReadReplicate)
    if replicatePending and not ns.marketBusy then C_Timer.After(0.5, ReadReplicate) end
end)
