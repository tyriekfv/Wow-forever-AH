-- CraftAdvisor: collects inventory, known recipes and TSM/Auctionator prices
-- into CraftAdvisorDB (SavedVariables) so they can be analysed outside the game.
-- Data is written to disk by the game on /reload or logout.
--
-- Files (load order is the .toc order; a file may only use what earlier files put into ns at load time):
--   Core.lua         shared namespace, state, helpers, settings, event dispatcher
--   Inventory.lua    bags, bank, location, auction mails
--   Prices.lua       TSM/Auctionator prices, /ca top
--   Endings.lua      gear with random endings ("of the Bear"): which one, what it is worth, good ones listed cheap
--   Professions.lua  recipe scans, /ca update
--   MarketScan.lua   full AH scan (replicate)
--   LiveScan.lua     "Refresh my items" (live per-item searches)
--   AhLog.lua        log of the user's own AH / mailbox actions
--   Ledger.lua       gold ledger: every money change with where / what for
--   Plan.lua         the trade plan Claude wrote (overwritten by plan.ps1)
--   Trade.lua        trade queue at the AH: Next = one action (buy / post / cancel), deals, undercuts
--   UI.lua           CraftAdvisor window, minimap icon
--   AHFrame.lua      the auction house window, shown in place of the game's
--   Commands.lua     /ca slash commands

local ADDON, ns = ...
ns.ADDON = ADDON
ns.AH_CUT = 0.05

CraftAdvisorDB = CraftAdvisorDB or {}

---------------------------------------------------------------------------
-- Shared state. Scalars that change at runtime are always read as ns.x
-- (never copied into a file-level local); tables may be cached.
---------------------------------------------------------------------------
ns.charKey = nil            -- set on PLAYER_LOGIN
ns.ahOpen = false
ns.marketBusy = false       -- a full scan is being read
ns.scanRequested = false    -- our full-scan request is waiting for the server
ns.scanRequestedAt = 0
ns.marketProgress = 0       -- 0..1 while reading a full scan
ns.replicateBy = nil        -- who asked for the full scan being read: CraftAdvisor | Auctionator | Blackthornes | another addon
ns.updating = false         -- /ca update running
ns.profIndex, ns.profTotal = 0, 0
ns.owned = {}               -- auctionID -> what we know about our own auction (filled on OWNED_AUCTIONS_UPDATED)

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
function ns.ItemIDFromLink(link)
    if not link then return nil end
    local id = link:match("item:(%d+)")
    return id and tonumber(id)
end

function ns.NameFromLink(link) return type(link) == "string" and link:match("%[(.-)%]") or nil end

function ns.Char()
    CraftAdvisorDB.chars = CraftAdvisorDB.chars or {}
    local c = CraftAdvisorDB.chars[ns.charKey]
    if not c then
        c = { professions = {} }
        CraftAdvisorDB.chars[ns.charKey] = c
    end
    c.professions = c.professions or {}
    return c
end

function ns.Market()
    CraftAdvisorDB.market = CraftAdvisorDB.market or {}
    return CraftAdvisorDB.market
end

function ns.Money(c)
    if not c then return "?" end
    return GetCoinTextureString and GetCoinTextureString(math.floor(c)) or tostring(c)
end

function ns.AgoText(t)
    if not t then return "never" end
    local m = math.floor((time() - t) / 60)
    if m < 60 then return m .. " min ago" end
    if m < 2880 then return string.format("%dh%02d ago", math.floor(m / 60), m % 60) end
    return math.floor(m / 1440) .. " days ago"
end

-- run fn once, 0.5 s after the last of a burst of calls (pass the same function value to coalesce)
local pending = {}
function ns.Soon(fn)
    if pending[fn] then return end
    pending[fn] = true
    C_Timer.After(0.5, function() pending[fn] = nil; fn() end)
end

StaticPopupDialogs["CRAFTADVISOR_SAVE"] = {
    text = "CraftAdvisor: data updated.\nReload the UI to write it to disk?",
    button1 = "Reload", button2 = CANCEL or "Cancel",
    OnAccept = function() ReloadUI() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

---------------------------------------------------------------------------
-- Settings: changed in the CraftAdvisor window, stored in CraftAdvisorDB.settings
---------------------------------------------------------------------------
ns.MAX_SCANS = 3              -- upper limit of the scansToKeep setting
local DEFAULTS = {
    trackSellers = false, scansToKeep = 3,
    openFirst = true,         -- our auction house window opens first (AHFrame.lua); false: only its button is shown
    -- trade queue (Trade.lua); money in copper
    minProfit = 500,         -- a snipe / disenchant deal must make at least this much (5s) ...
    minRoi = 15,
    minPerPress = 200,       -- ... and at least this much per press it takes, buying and posting (2s)
    minSaleRate = 10,        -- resale buys (snipes, buyouts) only for items TSM says sell: sale rate >= this % ...
    minSoldDay = 1,          -- ... and at least this many sold per day in the region             -- ... and at least this % of what it costs (deals compete by profit per gold anyway)
    vendorMinProfit = 50,    -- a below-vendor deal must make at least this much (50c; a merchant always pays)
    snipePct = 70,           -- snipe: buy at or below this % of the market value
    maxBuyUnit = 0,          -- never buy a unit above this price (0 = no limit)
    maxDeals = 100,          -- deals queued from one scan (best profit per gold first, while the budget lasts)
    budgetPct = 90,          -- spend at most this % of your gold per AH visit (the rest: deposits, repairs) ...
    budget = 0,              -- ... or this fixed amount when above 0
    postDuration = 3,        -- longest posting time: 1 = 2 h, 2 = 8 h, 3 = 24 h (8 h when 24 h costs a big deposit, Trade.lua)
}

function ns.Settings()
    local s = CraftAdvisorDB.settings
    if type(s) ~= "table" then s = {}; CraftAdvisorDB.settings = s end
    -- settings saved by older versions kept their old defaults: move those to the new ones once
    if (s.tradeV or 0) < 2 then
        if s.minProfit == 5000 then s.minProfit = nil end
        if s.vendorMinProfit == 200 then s.vendorMinProfit = nil end
        if s.budgetPct == 25 then s.budgetPct = nil end
        if s.maxDeals == 30 then s.maxDeals = nil end
        s.tradeV = 2
    end
    -- 2 was saved as "24 h", but in this game it means 8 h
    if s.tradeV < 3 then
        if s.postDuration == 2 then s.postDuration = nil end
        s.tradeV = 3
    end
    for k, v in pairs(DEFAULTS) do if s[k] == nil then s[k] = v end end
    if type(s.minimap) ~= "table" then s.minimap = {} end   -- LibDBIcon position / hidden
    return s
end
function ns.TrackSellers() return ns.Settings().trackSellers == true end
function ns.ScansToKeep()
    return math.max(1, math.min(ns.MAX_SCANS, math.floor(tonumber(ns.Settings().scansToKeep) or ns.MAX_SCANS)))
end

---------------------------------------------------------------------------
-- Events: each file registers its own handlers with ns.On(event, fn(event, arg1, arg2)).
-- Handlers of one event run in load order. Before PLAYER_LOGIN (no character yet) only
-- ADDON_LOADED (for this addon) and PLAYER_LOGIN reach the handlers.
-- A failing handler is reported through the game's error handler and doesn't stop the others.
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local handlers = {}

function ns.On(event, fn)
    if not handlers[event] then
        handlers[event] = {}
        pcall(frame.RegisterEvent, frame, event)   -- some events may not exist on this client
    end
    table.insert(handlers[event], fn)
end

frame:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
    elseif event ~= "PLAYER_LOGIN" and not ns.charKey then
        return
    end
    local list = handlers[event]
    if not list then return end
    for _, fn in ipairs(list) do
        xpcall(function() fn(event, arg1, arg2) end, geterrorhandler())
    end
end)

ns.On("ADDON_LOADED", function()
    CraftAdvisorDB = CraftAdvisorDB or {}
    CraftAdvisorDB.version = 1
    -- which addon build the game actually loaded (scripts compare it with the skill's .toc)
    local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    CraftAdvisorDB.addonVersion = meta and meta(ADDON, "Version") or "?"
    CraftAdvisorDB.addonLoaded = time()
    ns.Settings()
    -- before 1.3 the addon kept per-item price history in the file; the scripts keep it now
    if CraftAdvisorDB.market then CraftAdvisorDB.market.history = nil; CraftAdvisorDB.market.sellerHistory = nil end
end)

-- runs before every other PLAYER_LOGIN handler (Core.lua loads first)
ns.On("PLAYER_LOGIN", function()
    local realm = GetRealmName()
    ns.charKey = UnitName("player") .. ((realm and realm ~= "") and ("-" .. realm) or "")
    -- Forever has rulesets instead of realms, so the realm can be empty: migrate the old "Name-" key
    local old = CraftAdvisorDB.chars and CraftAdvisorDB.chars[UnitName("player") .. "-"]
    if old and old ~= CraftAdvisorDB.chars[ns.charKey] then
        CraftAdvisorDB.chars[ns.charKey] = old
        CraftAdvisorDB.chars[UnitName("player") .. "-"] = nil
    end
    ns.Char().class = select(2, UnitClass("player"))
    ns.Char().level = UnitLevel("player")
end)
