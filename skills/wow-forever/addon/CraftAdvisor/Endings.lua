-- CraftAdvisor: item endings ("of the Bear", "of the Whale").
-- Green gear drops with a random ending that decides its stats, and so its price: the same gloves can cost 98s "of the Bear"
-- and 9s "of the Whale". TSM's app data and the item ID know only the base item, i.e. a blend of all endings. So gear
-- with an ending is never bought for resale or posted at the blended price: it is priced against listings of the same
-- item WITH THE SAME ENDING, from the market scans and the live search before every action.
--
-- The ending is in the item link: the list of bonus IDs (fields 13 and up; 12727 = "of the Tiger" on any item), or the old
-- suffix field 7. Its key is that number as text; "" = the item without an ending; "?" = there is one, but it isn't known.
local _, ns = ...

ns.MAX_SAME_ENDING = 5        -- never hold more than this many of one item with one ending (bags + auctions)
local DAY = 86400
local KEEP_DAYS = 30          -- a price not seen for this long is forgotten
ns.ENDING_MAX = 2.5           -- an ending is worth at most this many times the base item's average sale price: what others
                              -- ask is no proof that anyone pays it (decided with the user 2026-12-18; may post below their asks)
local VENDOR_X = 2            -- a deal costs at most this many times what a merchant pays back: that caps the loss

-- endings worth buying, by armor type (armor subclass: 1 cloth, 2 leather, 3 mail)
local GOOD = {
    [1] = { ["of the Eagle"] = true, ["of Healing"] = true, ["of Magic"] = true },
    [2] = { ["of the Monkey"] = true, ["of Healing"] = true, ["of Magic"] = true },
    [3] = { ["of the Bear"] = true, ["of the Tiger"] = true },
}

-- saved: names[key] = "of the Tiger"; seen[id][key] = { v = price, n = scans, t = last time }
local function Saved()
    local e = CraftAdvisorDB.endings
    if type(e) ~= "table" then e = {}; CraftAdvisorDB.endings = e end
    e.names, e.seen = e.names or {}, e.seen or {}
    return e
end

-- weapon or armor? also returns the class and subclass (cached: asked for every listing of a full scan)
local gear = {}
function ns.IsGear(id)
    local g = gear[id]
    if not g then
        local Instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
        local class, sub
        if Instant then class, sub = select(6, Instant(id)) else class, sub = select(12, GetItemInfo(id)) end
        if not class then return false end
        g = { class == 2 or class == 4, class, sub }
        gear[id] = g
    end
    return g[1], g[2], g[3]
end

-- the ending's key in an item link; nil = no ending. Learns the ending's name when the link shows it.
function ns.EndingOf(link)
    local body = type(link) == "string" and link:match("item:([%-%d:]+)")
    if not body then return nil end
    local f = {}
    for v in (body .. ":"):gmatch("([^:]*):") do f[#f + 1] = v end
    local id, key = tonumber(f[1]), nil
    local bonuses = {}
    for i = 14, 13 + (tonumber(f[13]) or 0) do if tonumber(f[i]) then bonuses[#bonuses + 1] = tonumber(f[i]) end end
    if #bonuses > 0 then
        table.sort(bonuses)
        key = table.concat(bonuses, "+")
    elseif (tonumber(f[7]) or 0) ~= 0 then key = "s" .. f[7] end
    if not key then return nil end
    local names = Saved().names
    if not names[key] and id then
        local shown, base = link:match("|h%[(.-)%]|h"), GetItemInfo(id)
        if shown and base and #shown > #base + 1 and shown:sub(1, #base + 1) == base .. " " then names[key] = shown:sub(#base + 2) end
    end
    return key
end

function ns.EndingName(key) return key and Saved().names[key] end

-- the item's full name for the user
function ns.FullName(id, key)
    local name = GetItemInfo(id) or ("item " .. tostring(id))
    if not key or key == "" then return name end
    return name .. " " .. (ns.EndingName(key) or "(ending not known yet)")
end

---------------------------------------------------------------------------
-- What an ending is worth
---------------------------------------------------------------------------
-- prices: the listings of one item with one ending, cheapest first. Returns how many of them are far too cheap (the
-- next one costs at least double; never more than the cheaper half) and the price of the first normal one.
function ns.CheapOnes(prices)
    local n, k = #prices, 0
    for i = 1, math.floor((n - 1) / 2) do if prices[i + 1] >= 2 * prices[i] then k = i end end
    return k, prices[k + 1]
end

-- one or two listings prove little: their price counts only when it isn't below the blended market value
local function Trusted(id, prices)
    local k, v = ns.CheapOnes(prices)
    if not v then return nil end
    if #prices < 3 then
        local blend = ns.ValueOf(id)
        if not blend or v < blend then return nil end
    end
    return v, k
end

local function Cap(id, v)
    local avg = ns.HasTSM() and ns.TsmPrice("DBRegionSaleAvg", id) or ns.ValueOf(id)
    return avg and avg > 0 and math.min(v, math.floor(avg * ns.ENDING_MAX)) or v
end

-- the market price of an item with this ending: the listings given (live), else the last scans, capped (ENDING_MAX).
-- nil = not known. Second value: what others ask, when that is above the cap
function ns.EndingValue(id, key, prices)
    local v = prices and Trusted(id, prices)
    if not v then
        local e = Saved().seen[id]
        e = e and e[key]
        if e and time() - (e.t or 0) < KEEP_DAYS * DAY then v = e.v end
    end
    if not v then return nil end
    local capped = Cap(id, v)
    return capped, capped < v and v or nil
end

local function Prices(ladder)
    local out = {}
    for p, q in tostring(ladder or ""):gmatch("(%d+):(%d+)") do for _ = 1, math.min(tonumber(q), 50) do out[#out + 1] = tonumber(p) end end
    return out
end

-- a finished market scan: items[id].v[key] = "price:qty,...". Remembers the price of every ending
function ns.LearnEndings(items)
    local seen, now = Saved().seen, time()
    for id, keys in pairs(seen) do
        for key, e in pairs(keys) do if now - (e.t or 0) > KEEP_DAYS * DAY then keys[key] = nil end end
        if not next(keys) then seen[id] = nil end
    end
    for id, it in pairs(items) do
        for key, ladder in pairs(it.v or {}) do
            local v = Trusted(id, Prices(ladder))
            if v then
                seen[id] = seen[id] or {}
                local e = seen[id][key]
                -- the newest scan counts for a third: one odd scan doesn't move the price much
                if e then e.v, e.n, e.t = math.floor(e.v * 0.7 + v * 0.3 + 0.5), e.n + 1, now
                else seen[id][key] = { v = v, n = 1, t = now } end
            end
        end
    end
end

-- how many the player already has: in the bags and listed
local function Held(id, key)
    local n = ns.BagCount(id, key)
    for _, a in ipairs(ns.OwnAuctions()) do if a[2] == id and a[5] == key then n = n + a[3] end end
    return n
end

-- cheap listings of good endings in a scan: far below the next listing of the same item and ending, and close to what
-- a merchant pays back. sells(id) -> sells well?, sold per day. Returns buy steps for the trade queue
function ns.EndingDeals(scan, minProfit, minRoi, sells)
    local deals = {}
    for id, it in pairs(scan.items) do
        local isGear, class, sub = ns.IsGear(id)
        local good = it.v and isGear and class == 4 and GOOD[sub]
        local vendor = good and select(11, GetItemInfo(id)) or 0
        local ok, perDay
        if vendor > 0 then ok, perDay = sells(id) end
        if ok then
            for key, ladder in pairs(it.v) do
                local prices = Prices(ladder)
                local value, k = nil, 0
                if good[ns.EndingName(key) or ""] and #prices >= 3 then value, k = Trusted(id, prices) end
                if value and k > 0 then
                    value = math.min(value, ns.EndingValue(id, key) or value)
                    value = math.floor(Cap(id, value))
                    local most = math.min(k, ns.MAX_SAME_ENDING - Held(id, key), math.max(1, math.floor(perDay or 1)))
                    local net = value * (1 - ns.AH_CUT) - vendor * 0.2   -- about one deposit (8 h)
                    local qty, cost, top = 0, 0, 0
                    for i = 1, most do
                        local p = prices[i]
                        if p > vendor * VENDOR_X or p * 2 > value then break end
                        qty, cost, top = qty + 1, cost + p, p
                    end
                    local profit = net * qty - cost
                    if qty > 0 and profit >= minProfit and profit >= cost * minRoi then
                        table.insert(deals, { a = "buy", id = id, var = key, qty = qty, max = top, src = "ending", use = "resell", value = value,
                            profit = profit, cost = cost, why = string.format("good ending: worth about %s, a merchant pays %s back, profit about %s",
                                ns.Money(value), ns.Money(vendor), ns.Money(profit)) })
                    end
                end
            end
        end
    end
    return deals
end
