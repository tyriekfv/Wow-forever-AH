-- CraftAdvisor: the CraftAdvisor window (minimap icon or /ca) - actions, status, settings - and the minimap icon.
-- The auction house window is AHFrame.lua.
local ADDON, ns = ...
local Char, Settings, TrackSellers, ScansToKeep, AgoText = ns.Char, ns.Settings, ns.TrackSellers, ns.ScansToKeep, ns.AgoText
local live = ns.live

---------------------------------------------------------------------------
-- Scan buttons state + progress bar
---------------------------------------------------------------------------
local function RefreshScanButtons(w)
    local scan, prof, bar, liveBtn = w.scan, w.prof, w.bar, w.live
    if live.busy then
        liveBtn:SetText(string.format("Stop (%d/%d)", live.done + live.none + live.failed, #live.queue)); liveBtn:Enable()
    else
        liveBtn:SetText("Refresh my items")
        if ns.ahOpen and not ns.marketBusy then liveBtn:Enable() else liveBtn:Disable() end
    end
    if live.busy then
        local n = live.done + live.none + live.failed
        bar:SetStatusBarColor(0.7, 0.4, 1); bar:SetValue(ns.LiveProgress()); bar:Show()
        bar.text:SetText(string.format("My items %d/%d: %s", math.min(n + 1, #live.queue), #live.queue, live.state or ""))
    elseif ns.marketBusy then
        scan:SetText(string.format("Reading AH %d%%", math.floor(ns.marketProgress * 100))); scan:Disable()
        bar:SetStatusBarColor(0.2, 0.8, 0.3); bar:SetValue(ns.marketProgress); bar:Show()
        bar.text:SetText(string.format("Reading full scan (by %s): %d%%", ns.replicateBy or "?", math.floor(ns.marketProgress * 100)))
    elseif ns.scanRequested then
        -- the server gives no progress while preparing the snapshot: show elapsed time
        -- and a bar that creeps toward SCAN_WAIT (the timeout)
        local waited = time() - ns.scanRequestedAt
        scan:SetText(string.format("Waiting for server %ds", waited)); scan:Disable()
        bar:SetStatusBarColor(0.9, 0.7, 0.1); bar:SetValue(math.min(waited / ns.SCAN_WAIT, 1)); bar:Show()
        bar.text:SetText(string.format("Full scan: waiting for the server %ds", waited))
    elseif ns.updating then
        bar:SetStatusBarColor(0.3, 0.6, 1); bar:SetValue(ns.profTotal > 0 and (ns.profIndex - 1) / ns.profTotal or 0); bar:Show()
        bar.text:SetText(string.format("Professions %d/%d", ns.profIndex, ns.profTotal))
    else
        bar:Hide()
    end
    if not (ns.marketBusy or ns.scanRequested) then
        local cd = ns.MarketCooldown()
        if cd > 0 then
            scan:SetText(string.format("Scan market (%d:%02d)", math.floor(cd / 60), cd % 60))
        else
            scan:SetText("Scan market")
        end
        if ns.ahOpen then scan:Enable() else scan:Disable() end -- at the AH still clickable during the cooldown: Auctionator's scan may have reset the server timer differently
    end
    if ns.updating then prof:SetText(string.format("Professions %d/%d", ns.profIndex, ns.profTotal)); prof:Disable() else prof:SetText("Scan professions"); prof:Enable() end
end

-- text may be a function, so the tooltip shows current settings
local function Tooltip(btn, title, text)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title)
        GameTooltip:AddLine(type(text) == "function" and text() or text, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local SCAN_TIP = function()
    return "Full snapshot of the auction house for Claude's analysis (depth, prices, sellers).\n" ..
        "Runs only when you press this button. Server allows one per 15 min;\n" ..
        "other addons' full scans (Auctionator, Blackthornes 'Auto Scan') are not read but use up the same 15-min limit.\n" ..
        "Seller names: " .. (TrackSellers() and "saved" or "not saved") .. " (CraftAdvisor window: minimap icon or /ca).\n" ..
        "Keep the AH open until it finishes, then press Reload."
end
local PROF_TIP = "Opens each profession window for a moment, reads recipes and bags, then offers Reload."
local LIVE_TIP = "Live prices right now for your items only: your auctions plus the products and reagents of your recipes " ..
    "(items sold by merchants are skipped). One search per item, about 2 s each; no 15-min limit.\n" ..
    "Use it right before crafting or posting, then Reload so Claude sees it. Click again to stop.\nOnly at the auction house."

function ns.SaveAndReload()
    pcall(ns.ScanInventory)
    pcall(ns.ScanLocation)
    pcall(ns.RefreshPrices)
    ReloadUI()
end

local function ProgressBar(parent)
    local bar = CreateFrame("StatusBar", nil, parent)
    bar:SetHeight(14)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetMinMaxValues(0, 1)
    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.6)
    bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.text:SetPoint("CENTER", 0, 0)
    bar:Hide()
    return bar
end

---------------------------------------------------------------------------
-- CraftAdvisor window
---------------------------------------------------------------------------
local win

-- also printed by /ca status
function ns.StatusLines()
    local lines = {}
    table.insert(lines, "v" .. tostring(CraftAdvisorDB.addonVersion) .. "   " ..
        (ns.PriceSourceName() and ("|cff33ff99" .. ns.PriceSourceName() .. " OK|r") or "|cffff4444TSM / Auctionator not found|r"))
    local profs = {}
    for name, p in pairs(Char().professions or {}) do
        table.insert(profs, string.format("%s %s/%s", name, p.rank or "?", p.maxRank or "?"))
    end
    table.insert(lines, "Professions: " .. (#profs > 0 and table.concat(profs, ", ") or "none scanned yet"))
    table.insert(lines, "Bags: scanned " .. AgoText(Char().bagsScanned))
    local m = CraftAdvisorDB.market and CraftAdvisorDB.market.latest
    table.insert(lines, "Market scan: " .. (m and string.format("%s, %d items%s", AgoText(m.time), m.itemCount or 0, (m.by and m.by ~= "CraftAdvisor") and (" (by " .. m.by .. ")") or "") or "none yet") ..
        string.format("  (%d/%d kept)", ns.ScansHeld(), ScansToKeep()))
    local lv = CraftAdvisorDB.market and CraftAdvisorDB.market.live
    local nLive = 0
    for _ in pairs(lv and lv.items or {}) do nLive = nLive + 1 end
    table.insert(lines, "My items refresh: " .. (lv and lv.time and string.format("%s, %d items", AgoText(lv.time), nLive) or "never"))
    table.insert(lines, string.format("Logged: %d auction mails, %d AH actions", #(CraftAdvisorDB.mySales or {}), #(CraftAdvisorDB.ahLog or {})))
    return table.concat(lines, "\n")
end

local function RefreshWindow()
    if not (win and win:IsShown()) then return end
    RefreshScanButtons(win)
    win.status:SetText(ns.StatusLines())
    win.sellers:SetChecked(TrackSellers())
    win.openFirst:SetChecked(Settings().openFirst)
    win.keepText:SetText(tostring(ScansToKeep()))
    if ScansToKeep() <= 1 then win.keepMinus:Disable() else win.keepMinus:Enable() end
    if ScansToKeep() >= ns.MAX_SCANS then win.keepPlus:Disable() else win.keepPlus:Enable() end
end

local function Button(parent, text, width, onClick, tipTitle, tip)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", function() onClick(); RefreshWindow() end)
    if tipTitle then Tooltip(b, tipTitle, tip) end
    return b
end

local function CreateWindow()
    local ok, w = pcall(CreateFrame, "Frame", "CraftAdvisorFrame", UIParent, "BasicFrameTemplateWithInset")
    if not ok then   -- fallback: plain dark panel with a close button
        w = CreateFrame("Frame", "CraftAdvisorFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        if w.SetBackdrop then
            w:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = true, tileSize = 32, edgeSize = 24, insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        end
        local close = CreateFrame("Button", nil, w, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -2, -2)
    end
    w:SetSize(340, 420)
    w:SetPoint("CENTER")
    w:SetFrameStrata("DIALOG")
    w:SetClampedToScreen(true)
    w:SetMovable(true)
    w:EnableMouse(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    table.insert(UISpecialFrames, "CraftAdvisorFrame")   -- Esc closes it
    w:Hide()

    local title = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("CraftAdvisor")

    -- actions (wrapped, so the buttons always call the current module function)
    w.prof = Button(w, "Scan professions", 150, function() ns.UpdateAll() end, "Scan professions", PROF_TIP)
    w.prof:SetPoint("TOPLEFT", 16, -34)
    w.scan = Button(w, "Scan market", 150, function() ns.RequestMarketScan() end, "Scan market", function() return SCAN_TIP() .. "\nOnly at the auction house." end)
    w.scan:SetPoint("LEFT", w.prof, "RIGHT", 8, 0)
    w.live = Button(w, "Refresh my items", 150, function() ns.RefreshMyItems() end, "Refresh my items", LIVE_TIP)
    w.live:SetPoint("TOPLEFT", w.prof, "BOTTOMLEFT", 0, -6)
    local top = Button(w, "Top recipes", 150, function() ns.TopReport(10) end, "Top recipes",
        "Prints the 10 most profitable recipes you know into chat (TSM or Auctionator prices).")
    top:SetPoint("LEFT", w.live, "RIGHT", 8, 0)
    local save = Button(w, "Save + Reload", 308, ns.SaveAndReload, "Save + Reload",
        "Writes everything to disk (the game does it only on Reload / logout), so Claude sees fresh data.")
    save:SetPoint("TOPLEFT", w.live, "BOTTOMLEFT", 0, -6)
    w.bar = ProgressBar(w)
    w.bar:SetPoint("TOPLEFT", save, "BOTTOMLEFT", 2, -6)
    w.bar:SetPoint("RIGHT", save, "RIGHT", -2, 0)

    -- status
    local hdr = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hdr:SetPoint("TOPLEFT", save, "BOTTOMLEFT", 0, -30)
    hdr:SetText("Status")
    w.status = w:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    w.status:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, -4)
    w.status:SetWidth(308)
    w.status:SetJustifyH("LEFT")
    w.status:SetSpacing(2)

    -- settings (a new setting: DEFAULTS in Core.lua + a control here + reference.md)
    local shdr = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    shdr:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, -120)
    shdr:SetText("Settings")
    local cb = CreateFrame("CheckButton", nil, w, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", shdr, "BOTTOMLEFT", -4, -2)
    local cbText = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cbText:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    cbText:SetText("Save seller names in market scans")
    cb:SetScript("OnClick", function(self) Settings().trackSellers = self:GetChecked() and true or false; RefreshWindow() end)
    Tooltip(cb, "Save seller names", "Who sells what, for Claude's seller analysis. Applies to the next market scan; makes the saved file about twice as big.")
    w.sellers = cb

    local keepLbl = w:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    keepLbl:SetPoint("TOPLEFT", cb, "BOTTOMLEFT", 4, -8)
    keepLbl:SetText("Market scans kept until Reload:")
    w.keepMinus = CreateFrame("Button", nil, w, "UIPanelButtonTemplate")
    w.keepMinus:SetSize(22, 20)
    w.keepMinus:SetPoint("LEFT", keepLbl, "RIGHT", 8, 0)
    w.keepMinus:SetText("-")
    w.keepText = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    w.keepText:SetPoint("LEFT", w.keepMinus, "RIGHT", 8, 0)
    w.keepPlus = CreateFrame("Button", nil, w, "UIPanelButtonTemplate")
    w.keepPlus:SetSize(22, 20)
    w.keepPlus:SetPoint("LEFT", w.keepText, "RIGHT", 8, 0)
    w.keepPlus:SetText("+")
    w.keepMinus:SetScript("OnClick", function() Settings().scansToKeep = ScansToKeep() - 1; RefreshWindow() end)
    w.keepPlus:SetScript("OnClick", function() Settings().scansToKeep = ScansToKeep() + 1; RefreshWindow() end)
    local keepTip = "How many market scans the addon holds in its saved file. After a Reload the skill's scripts copy every scan " ..
        "into its own file, so 1 is enough if you Reload after each scan; more protects scans made without a Reload. " ..
        "Each scan adds about 2 MB (4 MB with seller names)."
    Tooltip(w.keepMinus, "Market scans kept", keepTip)
    Tooltip(w.keepPlus, "Market scans kept", keepTip)
    w.openFirst = CreateFrame("CheckButton", nil, w, "UICheckButtonTemplate")
    w.openFirst:SetSize(24, 24)
    w.openFirst:SetPoint("TOPLEFT", keepLbl, "BOTTOMLEFT", -4, -6)
    local firstText = w.openFirst:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    firstText:SetPoint("LEFT", w.openFirst, "RIGHT", 2, 0)
    firstText:SetText("Open CraftAdvisor first at the auction house")
    w.openFirst:SetScript("OnClick", function(self) Settings().openFirst = self:GetChecked() and true or false; RefreshWindow() end)
    Tooltip(w.openFirst, "Open CraftAdvisor first", "On: CraftAdvisor's window takes the place of the game's auction house window. " ..
        "Off: the usual window opens, with a CraftAdvisor button above it.")
    local note = w:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    note:SetPoint("TOPLEFT", w.openFirst, "BOTTOMLEFT", 4, -4)
    note:SetWidth(308)
    note:SetJustifyH("LEFT")
    note:SetText("Settings are saved on Reload / logout. /ca help - chat commands.")

    local elapsed = 0
    w:SetScript("OnShow", RefreshWindow)
    w:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed >= 0.5 then elapsed = 0; RefreshWindow() end
    end)
    return w
end

function ns.ToggleWindow()
    if not win then win = CreateWindow() end
    if win:IsShown() then win:Hide() else win:Show() end
end

---------------------------------------------------------------------------
-- Minimap icon through LibDBIcon (the same round button as Questie and most other addons)
---------------------------------------------------------------------------
local function SetupMinimap()
    local ldb = LibStub and LibStub("LibDataBroker-1.1", true)
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    if not (ldb and icon) or icon:IsRegistered(ADDON) then return end
    local obj = ldb:NewDataObject(ADDON, {
        type = "launcher",
        text = ADDON,
        icon = "Interface\\Icons\\INV_Misc_Coin_01",
        OnClick = function() ns.ToggleWindow() end,
        OnTooltipShow = function(tt)
            tt:AddLine(ADDON)
            local m = CraftAdvisorDB.market and CraftAdvisorDB.market.latest
            tt:AddLine("Market scan: " .. (m and AgoText(m.time) or "none yet"), 1, 1, 1)
            tt:AddLine("Bags: " .. AgoText(Char().bagsScanned), 1, 1, 1)
            tt:AddLine("Click: open the menu. Drag: move the icon.", 0.6, 0.6, 0.6)
        end,
    })
    icon:Register(ADDON, obj, Settings().minimap)
end

-- /ca minimap
function ns.ToggleMinimapIcon()
    local s, icon = Settings(), LibStub and LibStub("LibDBIcon-1.0", true)
    s.minimap.hide = not s.minimap.hide
    if icon then if s.minimap.hide then icon:Hide(ADDON) else icon:Show(ADDON) end end
    print("CraftAdvisor: minimap icon " .. (s.minimap.hide and "hidden (/ca minimap to show it again)" or "shown"))
end

ns.On("PLAYER_LOGIN", function() pcall(SetupMinimap) end)
