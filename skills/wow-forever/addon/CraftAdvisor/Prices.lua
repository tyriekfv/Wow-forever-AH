-- CraftAdvisor: item prices via the TSM public API (Auctionator as a fallback), and the /ca top report
local ADDON, ns = ...
local Char, Money = ns.Char, ns.Money

---------------------------------------------------------------------------
-- Prices (via Auctionator public API)
---------------------------------------------------------------------------
function ns.HasAuctionator()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

function ns.HasTSM()
    return type(TSM_API) == "table" and type(TSM_API.GetCustomPriceValue) == "function"
end

-- one TSM price source for an item; nil if TSM has no value (pcall: TSM errors on a bad source/item)
local function TsmPrice(source, id)
    local ok, v = pcall(TSM_API.GetCustomPriceValue, source, "i:" .. id)
    if ok and type(v) == "number" and v > 0 then return v end
end

ns.TsmPrice = TsmPrice   -- also used by Trade.lua (market, historical, disenchant values)

-- how well an item sells, from TSM's region data: sale rate (0-1: share of listings that sell) and units sold per day.
-- Asked as "x*1000" so the fractions survive TSM's rounding to whole numbers; if TSM already scaled them, undo that.
function ns.SalesOf(id)
    if not (ns.HasTSM and ns.HasTSM()) then return end
    local r, d = TsmPrice("DBRegionSaleRate*1000", id), TsmPrice("DBRegionSoldPerDay*1000", id)
    if not r then return end
    r, d = r / 1000, (d or 0) / 1000
    if r > 1 then r, d = r / 1000, d / 1000 end
    return math.floor(r * 1000 + 0.5) / 1000, math.floor(d * 100 + 0.5) / 100
end

-- what a resale is really worth: the region's average sale price when it is below the market value
-- (a few joke listings can pull the market value of a cheap item up tenfold)
function ns.ResaleValue(id, market)
    local avg = market and ns.HasTSM() and TsmPrice("DBRegionSaleAvg", id)
    return avg and avg < market and avg or market
end

-- the price name the price source reports in the status line
function ns.PriceSourceName()
    if ns.HasTSM() then return "TSM" elseif ns.HasAuctionator() then return "Auctionator" end
end

local function CollectItemIDs()
    local ids = {}
    for _, c in pairs(CraftAdvisorDB.chars or {}) do
        for id in pairs(c.bags or {}) do ids[id] = true end
        for id in pairs(c.bank or {}) do ids[id] = true end
        for _, p in pairs(c.professions or {}) do
            for _, r in ipairs(p.recipes or {}) do
                if r.output then ids[r.output] = true end
                for _, rg in ipairs(r.reagents) do ids[rg.id] = true end
            end
        end
    end
    -- items the trade queue holds or will act on
    local q = CraftAdvisorDB.queue
    if type(q) == "table" then
        for _, s in ipairs(q.steps or {}) do if s.id then ids[s.id] = true end end
        for _, k in ipairs({ "resell", "vendor", "de" }) do for id in pairs(q[k] or {}) do ids[id] = true end end
    end
    -- everything in the last market scan: Claude's plan looks for snipes, disenchant and below-vendor buys there too
    local m = CraftAdvisorDB.market
    if m and m.latest and m.latest.items then for id in pairs(m.latest.items) do ids[tonumber(id) or id] = true end end
    return ids
end

function ns.RefreshPrices()
    local tsm = ns.HasTSM()
    local api = (not tsm) and ns.HasAuctionator()
    local items = {}
    for id in pairs(CollectItemIDs()) do
        local name, _, quality, _, _, _, _, stack, _, _, sellPrice, classID, _, bindType = GetItemInfo(id)
        local e = { name = name, quality = quality, stack = stack, vendorSell = sellPrice, class = classID, bind = bindType }
        if tsm then
            -- lowest current buyout, else the recent / market value from TSM's AuctionDB
            e.ah = TsmPrice("DBMinBuyout", id) or TsmPrice("DBRecent", id) or TsmPrice("DBMarket", id)
            e.vendorBuy = TsmPrice("VendorBuy", id)
            -- for Claude's trade plans: market value, historical value, disenchant value
            e.market = TsmPrice("DBMarket", id)
            e.hist = TsmPrice("DBHistorical", id)
            e.de = TsmPrice("Destroy", id)
            e.saleAvg = TsmPrice("DBRegionSaleAvg", id)   -- region average price really paid
            e.saleRate, e.soldDay = ns.SalesOf(id)   -- region sale rate (0-1) and units sold per day
        elseif api then
            e.ah = api.GetAuctionPriceByItemID(ADDON, id)
            e.ageDays = api.GetAuctionAgeByItemID(ADDON, id)
            e.vendorBuy = api.GetVendorPriceByItemID(ADDON, id)
        end
        items[id] = e
    end
    CraftAdvisorDB.items = items
    CraftAdvisorDB.pricesUpdated = time()
    CraftAdvisorDB.auctionator = (tsm or api) and true or false   -- field name kept: the scripts read it
    CraftAdvisorDB.priceAddon = ns.PriceSourceName()
end

---------------------------------------------------------------------------
-- In-game quick report: /ca top
---------------------------------------------------------------------------
local function UnitCost(id)
    local e = CraftAdvisorDB.items and CraftAdvisorDB.items[id]
    if not e then return nil end
    local best
    if e.ah then best = e.ah end
    if e.vendorBuy and (not best or e.vendorBuy < best) then best = e.vendorBuy end
    return best
end

function ns.TopReport(n)
    ns.RefreshPrices()
    local rows = {}
    for _, p in pairs(Char().professions) do
        for _, r in ipairs(p.recipes) do
            local out = r.output and CraftAdvisorDB.items[r.output]
            if out and out.ah then
                local cost, ok = 0, true
                for _, rg in ipairs(r.reagents) do
                    local uc = UnitCost(rg.id)
                    if not uc then ok = false break end
                    cost = cost + uc * rg.qty
                end
                if ok then
                    local made = ((r.minMade or 1) + (r.maxMade or 1)) / 2
                    local revenue = out.ah * made * (1 - ns.AH_CUT)
                    table.insert(rows, { name = r.name, profit = revenue - cost, cost = cost })
                end
            end
        end
    end
    table.sort(rows, function(a, b) return a.profit > b.profit end)
    print("|cff33ff99CraftAdvisor|r top recipes (AH price -5% minus reagent cost):")
    for i = 1, math.min(n, #rows) do
        local r = rows[i]
        print(string.format("%d. %s: %s%s (cost %s)", i, r.name, r.profit < 0 and "-" or "", Money(math.abs(r.profit)), Money(r.cost)))
    end
    if #rows == 0 then print("No data yet: open your profession windows and do a TSM (or Auctionator) scan.") end
end

-- after Inventory.lua's logout handler (load order), so prices cover the final bag contents
ns.On("PLAYER_LOGOUT", function() pcall(ns.RefreshPrices) end)
