-- Minimal fake WoW client for testing CraftAdvisor's addon code outside the game (Lua 5.1).
-- Loads the addon files in .toc order (without the UI libraries / UI.lua) into one shared namespace
-- and lets a test fire events, run timers, and script the auction house's answers.
local M = {}
local unpack = unpack or table.unpack

M.now, M.clock, M.timers, M.printed = 1800000000, 100, {}, {}
function time() return M.now end
function GetTime() return M.clock end
date = os.date
function print(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end; table.insert(M.printed, table.concat(t, " ")) end
function geterrorhandler() return function(e) error(e, 0) end end
function hooksecurefunc(a, b, c)
    local tbl, name, fn = a, b, c
    if type(a) == "string" then tbl, name, fn = _G, a, b end
    local orig = tbl[name]
    tbl[name] = function(...) local r = { orig(...) }; fn(...); return unpack(r) end
end
C_Timer = {
    After = function(d, fn) table.insert(M.timers, { at = M.clock + d, fn = fn }) end,
    NewTicker = function(d, fn) local t = { cancelled = false }; function t:Cancel() self.cancelled = true end
        local function tick() if not t.cancelled then fn(); C_Timer.After(d, tick) end end
        C_Timer.After(d, tick); return t end,
}
-- advance the fake clock, running due timers in order
function M.Run(seconds)
    local stop = M.clock + (seconds or 30)
    for _ = 1, 100000 do
        table.sort(M.timers, function(x, y) return x.at < y.at end)
        local t = M.timers[1]
        if not t or t.at > stop then break end
        table.remove(M.timers, 1)
        M.clock = math.max(M.clock, t.at)
        t.fn()
    end
    M.clock = stop
end

-- frames: any method exists and does nothing, unless a test needs it
local frameMT
frameMT = { __index = function(t, k)
    if type(k) == "string" and k:sub(1, 1) == "_" then return nil end
    if k == "IsShown" then return function(self) return self._shown end end
    if k == "Show" then return function(self) self._shown = true end end
    if k == "Hide" then return function(self) self._shown = false end end
    if k == "SetScript" then return function(self, n, f) self._scripts = self._scripts or {}; self._scripts[n] = f end end
    if k == "SetScale" then return function(self, s) self._scale = s end end
    if k == "GetScale" then return function(self) return self._scale or 1 end end
    if k == "Click" then return function(self) self._scripts.OnClick(self) end end
    if k == "SetText" then return function(self, s) self._text = s end end
    if k == "GetText" then return function(self) return self._text end end
    if k == "SetAttribute" then return function(self, n, v) self._attr = self._attr or {}; self._attr[n] = v end end
    if k == "CreateFontString" or k == "CreateTexture" then return function() return setmetatable({}, frameMT) end end
    return function() end
end }
M.frames = {}
function CreateFrame(_, name) local f = setmetatable({}, frameMT); table.insert(M.frames, f); if name then _G[name] = f end; return f end
UIParent = CreateFrame()
UISpecialFrames, StaticPopupDialogs, SlashCmdList = {}, {}, {}
function StaticPopup_Show(n) M.popup = n end
function InCombatLockdown() return M.combat or false end
function ReloadUI() M.reloaded = true end

-- player
M.money = 1000000   -- 100g
function GetMoney() return M.money end
function UnitName() return "Tester" end
function GetRealmName() return "" end
function UnitClass() return "Mage", "MAGE" end
function UnitLevel() return 60 end
function GetRealZoneText() return "Orgrimmar" end
function GetSubZoneText() return "" end
M.spells = {}
function IsPlayerSpell(id) return M.spells[id] or false end

-- items: [id] = { name, quality, sell, classID, commodity }
M.items = {}
function GetItemInfo(id)
    local i = M.items[tonumber(id)]
    if not i then return nil end
    return i.name, "|Hitem:" .. id .. "|h[" .. i.name .. "]|h", i.quality or 1, 1, 1, "", "", i.commodity and 20 or 1, "", 0, i.sell or 0, i.classID or 7, i.sub or 0, i.bind or 0
end

-- bags: M.bags[bag][slot] = { id, count }
M.bags = { [0] = {}, {}, {}, {}, {} }
NUM_BAG_SLOTS = 4
C_Container = {
    GetContainerNumSlots = function(bag) return M.bags[bag] and 16 or 0 end,
    GetContainerItemLink = function(bag, slot) local s = M.bags[bag] and M.bags[bag][slot]; return s and (s[4] or ("|Hitem:" .. s[1] .. "|h[x]|h")) end,
    GetContainerItemInfo = function(bag, slot) local s = M.bags[bag] and M.bags[bag][slot]; return s and { stackCount = s[2], itemID = s[1], isBound = s[3] or false } end,
    GetContainerNumFreeSlots = function(bag) local n = 16; for _ in pairs(M.bags[bag] or {}) do n = n - 1 end; return n end,
    UseContainerItem = function(bag, slot) table.insert(M.used, { bag, slot }) end,
}
M.used = {}
ItemLocation = { CreateFromBagAndSlot = function(_, bag, slot) return { bag = bag, slot = slot } end }
C_Item = { GetItemID = function(loc) local s = M.bags[loc.bag][loc.slot]; return s and s[1] end, GetItemLink = function() return nil end }
Enum = { AuctionHouseSortOrder = { Price = 0 }, AuctionStatus = { Active = 0, Sold = 1 } }

-- auction house: listings[id] = { { unit, qty, auctionID?, own? } }; M.calls records protected calls
M.listings, M.calls, M.owned = {}, {}, {}
local function call(name, ...) table.insert(M.calls, { name, ... }) end
M.Search = function(key) M.lastSearch = key.itemID; table.insert(M.searches, key.itemID)
        C_Timer.After(0.2, function() M.Fire(M.items[key.itemID].commodity and "COMMODITY_SEARCH_RESULTS_UPDATED" or "ITEM_SEARCH_RESULTS_UPDATED",
            M.items[key.itemID].commodity and key.itemID or key) end) end
-- like the game: only the sell search finds gear with an ending
M.Found = function(key)
    local out = {}
    for _, l in ipairs(M.listings[key.itemID] or {}) do if M.sell or not l.link then out[#out + 1] = l end end
    return out
end
C_AuctionHouse = {
    MakeItemKey = function(id) return { itemID = id } end,
    GetItemKeyInfo = function() return {} end,
    IsThrottledMessageSystemReady = function() return true end,
    SendSellSearchQuery = function(key, sorts, own) assert(key.itemLevel == 0 and key.itemSuffix == 0, "sell search key"); M.sell = true; M.Search(key) end,
    SendSearchQuery = function(key) M.sell = false; M.Search(key) end,
    GetNumItemSearchResults = function(key) return #M.Found(key) end,
    GetItemSearchResultInfo = function(key, i) local l = M.Found(key)[i]; return { buyoutAmount = l[1], quantity = l[2], auctionID = l[3], containsOwnerItem = l.own, itemLink = l.link } end,
    HasSearchResults = function() return true end,
    HasFullCommoditySearchResults = function() return true end,
    HasFullItemSearchResults = function() return true end,
    GetNumCommoditySearchResults = function(id) return #(M.listings[id] or {}) end,
    GetCommoditySearchResultInfo = function(id, i) local l = M.listings[id][i]; return { unitPrice = l[1], quantity = l[2], numOwnerItems = l.own and l[2] or 0 } end,
    StartCommoditiesPurchase = function(id, n) call("StartCommoditiesPurchase", id, n) end,
    ConfirmCommoditiesPurchase = function(id, n) call("ConfirmCommoditiesPurchase", id, n) end,
    CancelCommoditiesPurchase = function() call("CancelCommoditiesPurchase") end,
    PlaceBid = function(a, amount) call("PlaceBid", a, amount) end,
    PostCommodity = function(loc, dur, n, unit) call("PostCommodity", loc.bag, loc.slot, dur, n, unit) end,
    PostItem = function(loc, dur, n, bid, buyout) call("PostItem", loc.bag, loc.slot, dur, n, buyout) end,
    CalculateCommodityDeposit = function(_, dur) return M.Deposit(dur) end,
    CalculateItemDeposit = function(loc, dur) assert(loc.bag, "item location"); return M.Deposit(dur) end,
    CancelAuction = function(a) call("CancelAuction", a) end,
    QueryOwnedAuctions = function() end,
    CloseAuctionHouse = function() M.Fire("AUCTION_HOUSE_CLOSED") end,
    GetNumOwnedAuctions = function() return #M.owned end,
    GetOwnedAuctionInfo = function(i) local o = M.owned[i]; return o and { auctionID = o[1], itemKey = { itemID = o[2] }, quantity = o[3], buyoutAmount = o[4], itemLink = o[5], status = 0 } end,
}
M.searches = {}
M.deposit8 = 50   -- deposit for 8 h; like the game 2 h costs a quarter, 24 h three times that
M.Deposit = function(dur) return M.deposit8 * ({ 0.25, 1, 3 })[dur] end
-- full scan: M.replicate[i] = { name, count, buyout, owner, id, link }; a listing with .late has no link until it was asked for
M.replicate = {}
C_AuctionHouse.ReplicateItems = function() C_Timer.After(1, function() M.Fire("REPLICATE_ITEM_LIST_UPDATE") end) end
C_AuctionHouse.GetNumReplicateItems = function() return #M.replicate end
C_AuctionHouse.GetReplicateItemInfo = function(i) local r = M.replicate[i + 1]
    return r[1], nil, r[2], 1, true, 1, "", 0, 0, r[3], 0, nil, nil, r[4], nil, 0, r[5], true end
C_AuctionHouse.GetReplicateItemLink = function(i) local r = M.replicate[i + 1]; if not r.late then return r[6] end end
C_Item.RequestLoadItemDataByID = function(id) for _, r in ipairs(M.replicate) do if r[5] == id then r.late = nil end end end

-- mailbox: M.inbox[i] = { money, cod, items }; M.looted records AutoLootMailItem(i)
M.inbox, M.looted = {}, {}
function GetInboxNumItems() return #M.inbox end
function GetInboxHeaderInfo(i) local m = M.inbox[i]; if not m then return end
    return nil, nil, "Sender", "Subject", m[1] or 0, m[2] or 0, 3, m[3] or 0 end
function AutoLootMailItem(i) table.insert(M.looted, i); local m = table.remove(M.inbox, i); if m and m[1] then M.SetMoney(M.money + m[1]) end end

-- load the addon
local frame
function M.Load(dir, files)
    local ns = {}
    for _, f in ipairs(files) do
        local chunk = assert(loadfile(dir .. "/" .. f))
        chunk("CraftAdvisor", ns)
    end
    M.ns = ns
    for _, f in ipairs(M.frames) do if f._scripts and f._scripts.OnEvent then frame = f; break end end
    return ns
end
function M.Fire(event, a1, a2) frame._scripts.OnEvent(frame, event, a1, a2) end
function M.SetMoney(m) M.money = m; M.Fire("PLAYER_MONEY") end
function M.Last(n) return M.calls[#M.calls - (n or 0)] end
function M.Printed(pat) for _, p in ipairs(M.printed) do if p:find(pat) then return true end end return false end
return M
