-- CraftAdvisor: bags, bank, character location, auction mails
local _, ns = ...
local Char, ItemIDFromLink = ns.Char, ns.ItemIDFromLink

---------------------------------------------------------------------------
-- Containers
---------------------------------------------------------------------------
local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink

local function SlotCount(bag, slot)   -- count, soulbound
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        return info and info.stackCount or 0, info and info.isBound or false
    end
    local _, count = GetContainerItemInfo(bag, slot)
    return count or 0, false
end

-- items = { [id] = count }, bound = { [id] = true } for items with a soulbound copy (they can't be sold on the AH)
local function ScanBags(bagList)
    local items, bound = {}, {}
    for _, bag in ipairs(bagList) do
        local n = GetNumSlots(bag) or 0
        for slot = 1, n do
            local id = ItemIDFromLink(GetSlotLink(bag, slot))
            if id then
                local count, isBound = SlotCount(bag, slot)
                items[id] = (items[id] or 0) + count
                if isBound then bound[id] = true end
            end
        end
    end
    return items, bound
end

function ns.ScanInventory()
    local bags = {}
    for b = 0, (NUM_BAG_SLOTS or 4) do table.insert(bags, b) end
    local c = Char()
    c.bags, c.bound = ScanBags(bags)
    c.money = GetMoney()
    c.canDE = (IsPlayerSpell and IsPlayerSpell(13262)) or false   -- Disenchant: plan.ps1 drafts disenchant buys only then
    c.bagsScanned = time()
end

local function ScanBank()
    local bags = { BANK_CONTAINER or -1 }
    local first = (NUM_BAG_SLOTS or 4) + 1
    for b = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do table.insert(bags, b) end
    local c = Char()
    c.bank = ScanBags(bags)
    c.bankScanned = time()
end

---------------------------------------------------------------------------
-- Location: last known position of the character (zone, subzone, map coords).
-- Updated on zone changes and before every save; reaches disk on /reload or logout,
-- so it is "where the character was at the last save", not live.
---------------------------------------------------------------------------
function ns.ScanLocation()
    local loc = {
        zone = GetRealZoneText and GetRealZoneText() or nil,
        subZone = GetSubZoneText and GetSubZoneText() or nil,
        t = time(),
    }
    if loc.subZone == "" then loc.subZone = nil end
    if IsInInstance then
        local inInst, kind = IsInInstance()
        if inInst then loc.instance = kind end   -- "party" | "raid" | "pvp" | "arena" | "scenario"
    end
    if C_Map and C_Map.GetBestMapForUnit then
        local mapID = C_Map.GetBestMapForUnit("player")
        if mapID then
            loc.mapID = mapID
            local info = C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
            if info and info.name then loc.map = info.name end
            -- nil inside instances: the game hides coordinates there
            local pos = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(mapID, "player")
            if pos then
                local x, y = pos:GetXY()
                if x and y and (x > 0 or y > 0) then
                    loc.x = math.floor(x * 1000 + 0.5) / 10   -- percent, 1 decimal, like /way
                    loc.y = math.floor(y * 1000 + 0.5) / 10
                end
            end
        end
    end
    Char().location = loc
end

function ns.LocationText(loc)
    if not loc then return "unknown" end
    local s = loc.zone or loc.map or "?"
    if loc.subZone then s = s .. " - " .. loc.subZone end
    if loc.x then s = s .. string.format(" (%.1f, %.1f)", loc.x, loc.y) end
    return s
end

---------------------------------------------------------------------------
-- Own AH results, read from the mailbox while it is open (no automation:
-- we only read mail headers/invoices the game already shows). Stored in
-- CraftAdvisorDB.mySales: { kind = sold|bought|expired|cancelled, item, qty, price (total
-- buyout), net, t (approx. time the mail arrived), exp (mail expiry), char }.
---------------------------------------------------------------------------
local MAIL_LIFE = 30 * 86400
local function SubjectPattern(fmt)   -- "Auction expired: %s" -> "^Auction expired: (.+)$"
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%s", "(.+)")
    return "^" .. p .. "$"
end

local function SameSale(a, b)
    return a.kind == b.kind and a.item == b.item and a.price == b.price and a.qty == b.qty
        and math.abs((a.exp or 0) - (b.exp or 0)) < 600
end

local function ScanMail()
    if not GetInboxNumItems or not GetInboxHeaderInfo then return end
    local log = CraftAdvisorDB.mySales or {}
    CraftAdvisorDB.mySales = log
    local pats = { expired = SubjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT), cancelled = SubjectPattern(AUCTION_REMOVED_MAIL_SUBJECT) }
    local now, nBefore, found = time(), #log, {}
    for i = 1, (GetInboxNumItems() or 0) do
        local _, _, _, subject, money, _, daysLeft = GetInboxHeaderInfo(i)
        local e
        local ok, invType, itemName, player, bid, buyout, _, consignment, _, _, _, count = false
        if GetInboxInvoiceInfo then
            ok, invType, itemName, player, bid, buyout, _, consignment, _, _, _, count = pcall(GetInboxInvoiceInfo, i)
        end
        if ok and invType == "seller" and itemName then
            e = { kind = "sold", item = itemName, qty = count or 1, price = buyout or bid, net = money, cut = consignment }
        elseif ok and invType == "buyer" and itemName then
            e = { kind = "bought", item = itemName, qty = count or 1, price = buyout or bid }
        elseif type(subject) == "string" then
            for kind, p in pairs(pats) do
                local name = p and subject:match(p)
                if name then
                    e = { kind = kind, item = name }
                    if GetInboxItem then   -- returned item: count is the 4th value on new clients, 3rd on old ones
                        local r = { GetInboxItem(i, 1) }
                        e.qty = (#r >= 6 and r[4]) or r[3]
                    end
                    e.id = GetInboxItemLink and ItemIDFromLink(GetInboxItemLink(i, 1))
                end
            end
        end
        if e then
            e.exp = math.floor(now + (daysLeft or 0) * 86400)
            table.insert(found, e)
        end
    end
    -- add only mails not logged by an earlier scan (identical sales in one scan are all kept)
    local added = 0
    for k, e in ipairs(found) do
        local inScan, inLog = 0, 0
        for j = 1, k do if SameSale(found[j], e) then inScan = inScan + 1 end end
        for j = math.max(1, nBefore - 500), nBefore do if SameSale(log[j], e) then inLog = inLog + 1 end end
        if inScan > inLog then
            e.t = e.exp - MAIL_LIFE; e.char = ns.charKey
            table.insert(log, e); added = added + 1
        end
    end
    while #log > 3000 do table.remove(log, 1) end
    if added > 0 then
        print(string.format("|cff33ff99CraftAdvisor|r logged %d new auction mail(s) (sales/expired); /reload or logout saves them", added))
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- one function value each, so Soon() can coalesce bursts of events
local function SafeScanMail() pcall(ScanMail) end
local function SafeScanLocation() pcall(ns.ScanLocation) end

ns.On("PLAYER_LOGIN", function()
    ns.ScanInventory()
    pcall(ns.ScanLocation)
end)
ns.On("PLAYER_LOGOUT", function()
    pcall(ns.ScanInventory)
    pcall(ns.ScanLocation)
end)
for _, e in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_MONEY" }) do
    ns.On(e, function() ns.Soon(ns.ScanInventory) end)
end
for _, e in ipairs({ "BANKFRAME_OPENED", "PLAYERBANKSLOTS_CHANGED" }) do
    ns.On(e, function() ns.Soon(ScanBank) end)
end
for _, e in ipairs({ "MAIL_SHOW", "MAIL_INBOX_UPDATE" }) do
    ns.On(e, function() ns.Soon(SafeScanMail) end)
end
for _, e in ipairs({ "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "PLAYER_ENTERING_WORLD" }) do
    ns.On(e, function() ns.Soon(SafeScanLocation) end)
end
