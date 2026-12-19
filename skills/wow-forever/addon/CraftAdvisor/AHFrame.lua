-- CraftAdvisor: the auction house window. It takes the place of the game's own window, the way TSM does.
--
-- The game's window must stay "shown": hiding it ends the visit to the auctioneer. So it is scaled down to nothing while
-- ours is open and gets its own scale back as soon as ours closes (only the scale is touched: no moving, no hooks).
-- When TSM has opened its window, TSM has already put the game's window away: ours then only lies on top of TSM's, and
-- nothing of TSM or the game is changed.
-- If our window can't be built, the game's window is left alone.
--
-- Protected calls: Next (Trade.lua) and the Cancel button of "My auctions" below. One call per click, made in the click.
local _, ns = ...
local Settings, Money = ns.Settings, ns.Money

local W, H = 860, 600
local ROWS, ROW_H = 16, 20
local TINY = 0.001              -- same as TSM's
local TSM_TAB = "TSM_AH_TAB"    -- TSM's tab on the game's window

local C = {
    bg = { 0.07, 0.07, 0.09, 0.98 }, bar = { 0.11, 0.11, 0.14, 1 }, card = { 0.14, 0.14, 0.18, 1 }, line = { 0.25, 0.25, 0.31, 1 },
    btn = { 0.20, 0.20, 0.26, 1 }, hover = { 0.29, 0.29, 0.37, 1 }, go = { 0.10, 0.45, 0.30, 1 }, goHover = { 0.13, 0.57, 0.38, 1 },
    odd = { 1, 1, 1, 0.03 }, even = { 1, 1, 1, 0 }, now = { 0.20, 0.80, 0.50, 0.16 },
}
local KIND = { buy = "|cff5fd38dBuy|r", post = "|cffffd100Post|r", cancel = "|cffff8a65Cancel|r" }
local SRC = { plan = "Claude's plan", snipe = "snipe", ending = "good ending", de = "disenchant", vendor = "to merchant", undercut = "my auctions", clear = "buyout", resell = "resale" }

local win, opener
local page = "queue"
local savedScale       -- set while the game's window is scaled down by us: its own scale
local hideLater        -- our window should be hidden as soon as combat ends

---------------------------------------------------------------------------
-- The game's window
---------------------------------------------------------------------------
local function Blizzard() return _G.AuctionHouseFrame end
local function Away(f) return (f:GetScale() or 1) < 0.01 end
local function Locked(f) return InCombatLockdown() and f:IsProtected() end
-- TSM's window is open: the game's one is put away, and not by us
local function TsmOpen()
    local f = Blizzard()
    return f ~= nil and Away(f) and not savedScale
end

local function PutAway()
    local f = Blizzard()
    if not f or Away(f) or Locked(f) then return end
    savedScale = f:GetScale() or 1
    f:SetScale(TINY)
end
local function BringBack()
    local f = Blizzard()
    if not (f and savedScale) or Locked(f) then return end
    if Away(f) then f:SetScale(savedScale) end
    savedScale = nil
end

---------------------------------------------------------------------------
-- Widgets: flat and dark
---------------------------------------------------------------------------
local function Fill(f, color)
    local t = f:CreateTexture(nil, "BACKGROUND")
    t:SetAllPoints()
    t:SetColorTexture(unpack(color))
    return t
end
local function Box(parent, color, w, h)
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(w, h)
    Fill(f, color)
    return f
end
local function Text(parent, font, w, justify)
    local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    t:SetWidth(w)
    t:SetJustifyH(justify or "LEFT")
    t:SetWordWrap(false)
    return t
end
-- main: the green button. title: the tooltip's first line when it differs from the text
local function FlatButton(parent, text, w, h, onClick, tip, main, title)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h)
    b.fill = Fill(b, main and C.go or C.btn)
    b.on = false    -- a selected tab
    b.label = Text(b, main and "GameFontHighlight" or "GameFontHighlightSmall", w - 8, "CENTER")
    b.label:SetPoint("CENTER", 0, 0)
    b.label:SetText(text)
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function(self)
        self.fill:SetColorTexture(unpack(main and C.goHover or C.hover))
        if not tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title or text)
        GameTooltip:AddLine(tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self)
        self.fill:SetColorTexture(unpack(self.on and C.hover or main and C.go or C.btn))
        GameTooltip:Hide()
    end)
    return b
end

-- a list with columns { title, width, justify }, scrolled with the mouse wheel. fill(row, entry) writes row.cells.
-- An entry's id gives the icon and the item tooltip, its why a line in the tooltip.
local function List(parent, cols, fill)
    local l = { rows = {}, offset = 0, data = {} }
    local function Cells(f, font)
        local cells, x = {}, 30
        for i, c in ipairs(cols) do
            local t = Text(f, font, c[2] - 8, c[3])
            t:SetPoint("LEFT", x, 0)
            cells[i], x = t, x + c[2]
        end
        return cells
    end
    l.head = Box(parent, C.bar, W - 24, 18)
    for i, t in ipairs(Cells(l.head, "GameFontNormalSmall")) do t:SetText(cols[i][1]) end
    for i = 1, ROWS do
        local r = CreateFrame("Button", nil, parent)
        r:SetSize(W - 24, ROW_H)
        r:SetPoint("TOPLEFT", l.head, "BOTTOMLEFT", 0, -(i - 1) * ROW_H)
        r.base = i % 2 == 1 and C.odd or C.even
        r.fill = Fill(r, r.base)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(16, 16)
        r.icon:SetPoint("LEFT", 8, 0)
        r.cells = Cells(r)
        r:SetScript("OnEnter", function(self)
            local e = self.entry
            if not e then return end
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. e.id)
            if e.why then GameTooltip:AddLine(e.why, 0.6, 0.9, 0.7, true) end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        l.rows[i] = r
    end
    l.empty = Text(parent, "GameFontDisable", W - 80, "CENTER")
    l.empty:SetPoint("TOP", l.head, "BOTTOM", 0, -40)
    l.empty:SetWordWrap(true)
    l.more = Text(parent, "GameFontDisableSmall", 220, "RIGHT")
    l.more:SetPoint("BOTTOMRIGHT", l.head, "TOPRIGHT", -4, 4)
    function l.Draw()
        local n = #l.data
        l.offset = math.max(0, math.min(l.offset, n - ROWS))
        for i, r in ipairs(l.rows) do
            local e = l.data[i + l.offset]
            r.entry = e
            if e then
                local GetIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon
                r.icon:SetTexture(GetIcon and GetIcon(e.id) or 134400)   -- 134400: question mark
                r.fill:SetColorTexture(unpack(r.base))
                fill(r, e)
                r:Show()
            else r:Hide() end
        end
        if n == 0 then l.empty:Show() else l.empty:Hide() end
        l.more:SetText(n > ROWS and string.format("%d-%d of %d (mouse wheel)", l.offset + 1, l.offset + ROWS, n) or "")
    end
    parent:EnableMouseWheel(true)
    parent:SetScript("OnMouseWheel", function(_, delta) l.offset = l.offset - delta * 3; l.Draw() end)
    return l
end

local function Page(w)
    local p = CreateFrame("Frame", nil, w)
    p:SetPoint("TOPLEFT", 12, -44)
    p:SetSize(W - 24, 506)
    return p
end

---------------------------------------------------------------------------
-- Page 1: the trade queue
---------------------------------------------------------------------------
-- about what a buy step gains, after the auction house cut; nil when the step doesn't say
local function Profit(s)
    if s.a ~= "buy" then return nil end
    if s.profit then return s.profit end
    if s.use == "resell" and s.value and s.max then
        return ((not s.var and ns.ResaleValue(s.id, s.value) or s.value) * (1 - ns.AH_CUT) - s.max) * (s.qty or 1)
    end
end

local function CreateQueuePage(w)
    local p = Page(w)
    local card = Box(p, C.card, W - 24, 92)
    card:SetPoint("TOPLEFT", 0, 0)
    p.action = Text(card, "GameFontHighlight", 580)
    p.action:SetPoint("TOPLEFT", 12, -10)
    p.action:SetHeight(74)
    p.action:SetJustifyV("TOP")
    p.action:SetWordWrap(true)
    p.next = FlatButton(card, "Next", 150, 48, function() ns.TradeNext() end,
        "Does the action shown on the left: one buy, post or cancel per press. You can bind a key: Key Bindings > AddOns > CraftAdvisor.", true)
    p.next:SetPoint("TOPRIGHT", -12, -22)
    p.skip = FlatButton(card, "Skip", 60, 48, function() ns.TradeSkip() end, "Drop this step and go to the next one.")
    p.skip:SetPoint("RIGHT", p.next, "LEFT", -6, 0)

    p.msg = Text(p, "GameFontDisableSmall", W - 40)
    p.msg:SetPoint("TOPLEFT", 4, -99)

    local deals = FlatButton(p, "Find deals", 100, 24, function() ns.FindDeals() end,
        "Snipes, disenchant buys and below-vendor items in your last market scan (Scan market first). TSM values when TSM has them.")
    deals:SetPoint("TOPLEFT", 0, -118)
    local resell = FlatButton(p, "Post resale items", 120, 24, function() ns.QueueResell() end,
        "Queues a post for everything you bought to resell, and for enchanting materials in your bags.")
    resell:SetPoint("LEFT", deals, "RIGHT", 6, 0)
    local clear = FlatButton(p, "Clear queue", 90, 24, function() ns.TradeClear() end, "Removes every step.")
    clear:SetPoint("LEFT", resell, "RIGHT", 6, 0)
    p.de = ns.SetupDisenchantButton(p)   -- the game's secure button: it keeps the game's look
    p.de:SetPoint("LEFT", clear, "RIGHT", 6, 0)

    p.list = List(p, { { "", 60 }, { "Item", 245 }, { "Qty", 45, "RIGHT" }, { "Presses", 55, "RIGHT" }, { "Price", 100, "RIGHT" }, { "Total", 110, "RIGHT" },
        { "Profit about", 105, "RIGHT" }, { "From", 91, "RIGHT" } }, function(r, s)
        local c = r.cells
        local price = s.a == "buy" and s.max or s.price
        c[1]:SetText(KIND[s.a] or s.a)
        c[2]:SetText(ns.StepName(s) .. (ns.TradeParked(s) and " |cffaaaaaa(in mail)|r" or ""))
        c[3]:SetText(tostring(s.qty or 1))
        c[4]:SetText(tostring(ns.Presses(s) or ""))
        c[5]:SetText(price and Money(price) or "")
        c[6]:SetText(price and Money(price * (s.qty or 1)) or "")
        local g = Profit(s)
        c[7]:SetText(g and ((g < 0 and "-" or "") .. Money(math.abs(g))) or "")
        c[8]:SetText(SRC[s.src] or s.src or "")
        if s == p.current then r.fill:SetColorTexture(unpack(C.now)) end
    end)
    p.list.head:SetPoint("TOPLEFT", 0, -164)
    p.list.empty:SetText("The queue is empty. Press Scan market: deals are found when it finishes.\n" ..
        "For a full plan: Scan market, Save + Reload, ask Claude for a plan, then /reload.")

    function p.Refresh()
        local T = ns.trade
        local s = ns.TradeCurrent()
        p.current = s
        p.action:SetText((s and s.why and T.phase ~= "job") and (T.text .. "\n|cffaaaaaa" .. s.why .. "|r") or T.text)
        local can = (T.phase == "ready" or T.phase == "confirm") and T.fn ~= nil
        p.next.label:SetText(T.phase == "confirm" and "Confirm" or can and "Next: do it" or "Next")
        p.msg:SetText(T.msg or "")
        p.list.data = ns.TradeQueue().steps
        p.list.Draw()
        if not InCombatLockdown() then
            local id = ns.NextToDisenchant()
            if id and ns.CanDisenchant() then p.de:SetText("Disenchant " .. ns.ItemName(id)); p.de:Show() else p.de:Hide() end
        end
    end
    return p
end

---------------------------------------------------------------------------
-- Page 2: my auctions
---------------------------------------------------------------------------
local function AskOwned()
    if ns.ahOpen then pcall(C_AuctionHouse.QueryOwnedAuctions, {}) end
end

local function CreateAuctionsPage(w)
    local p = Page(w)
    local check = FlatButton(p, "Check my auctions", 140, 24, function() ns.SelectAHPage("queue"); ns.CheckUndercuts() end,
        "Searches each item you have listed. Cheaper listings below market are bought out when reselling them pays and it fits the budget; " ..
        "your auctions priced above market are cancelled and reposted at market. Nothing is ever undercut. The steps go into the trade queue.")
    check:SetPoint("TOPLEFT", 0, 0)
    local again = FlatButton(p, "Refresh list", 100, 24, AskOwned, "Asks the server for your auctions again.")
    again:SetPoint("LEFT", check, "RIGHT", 6, 0)
    p.sum = Text(p, "GameFontHighlightSmall", 400)
    p.sum:SetPoint("LEFT", again, "RIGHT", 12, 0)

    local sure   -- the auction whose Cancel was pressed once
    p.list = List(p, { { "Item", 330 }, { "Qty", 60, "RIGHT" }, { "Your price", 125, "RIGHT" }, { "Market", 125, "RIGHT" }, { "Of market", 80, "RIGHT" } },
        function(r, a)
            local c = r.cells
            local market
            if a.var then market = ns.EndingValue(a.id, a.var) else market = ns.ValueOf(a.id) end
            c[1]:SetText(a.name)
            c[2]:SetText(tostring(a.qty))
            c[3]:SetText(a.unit and Money(a.unit) or "bid only")
            c[4]:SetText(market and Money(market) or "?")
            local pct = market and market > 0 and a.unit and a.unit / market * 100
            c[5]:SetText(pct and string.format("%s%.0f%%|r", pct > 105 and "|cffff8a65" or "|cff5fd38d", pct) or "")
            r.cancel.label:SetText(sure == a.auction and "Sure?" or "Cancel")
        end)
    p.list.head:SetPoint("TOPLEFT", 0, -50)
    p.list.empty:SetText("You have no active auctions.")
    for _, r in ipairs(p.list.rows) do
        r.cancel = FlatButton(r, "Cancel", 64, 16, function()
            local a = r.entry
            if not a then return end
            if sure ~= a.auction then sure = a.auction; return p.list.Draw() end
            sure = nil
            local phase = ns.trade.phase
            if phase ~= "idle" and phase ~= "ready" then
                p.list.Draw()
                return print("CraftAdvisor: wait until the trade queue's current action is done")
            end
            C_AuctionHouse.CancelAuction(a.auction)
            p.list.Draw()
        end, "Cancels this auction: the deposit is lost and the items come back by mail. Asks once more.")
        r.cancel:SetPoint("RIGHT", -8, 0)
    end

    function p.Refresh()
        local list, total = {}, 0
        for _, a in ipairs(ns.OwnAuctions()) do
            table.insert(list, { auction = a[1], id = a[2], qty = a[3], unit = a[4], var = a[5], name = ns.FullName(a[2], a[5]) })
            total = total + (a[4] or 0) * a[3]
        end
        table.sort(list, function(x, y) if x.name ~= y.name then return x.name < y.name end return x.auction < y.auction end)
        p.sum:SetText(#list > 0 and string.format("%d auction(s), listed for %s", #list, Money(total)) or "")
        p.list.data = list
        p.list.Draw()
    end
    return p
end

---------------------------------------------------------------------------
-- The window
---------------------------------------------------------------------------
local ShowOurs, HideOurs

-- the queue page holds the secure Disenchant button, so pages can't change in combat
function ns.SelectAHPage(name)
    if InCombatLockdown() then return print("CraftAdvisor: not in combat") end
    page = name
    for n, b in pairs(win.tabs) do
        b.on = n == name
        b.fill:SetColorTexture(unpack(b.on and C.hover or C.btn))
        if b.on then win.pages[n]:Show() else win.pages[n]:Hide() end
    end
    if name == "auctions" then AskOwned() end
    ns.TradeRefresh()
end

local function TsmTab()
    local lib = LibStub and LibStub("LibAHTab-1-0", true)
    return lib and lib:DoesIDExist(TSM_TAB) and lib:GetButton(TSM_TAB) or nil
end
local function GoTsm()
    if TsmOpen() then return HideOurs() end      -- it is right underneath
    local tab = TsmTab()
    if not tab then return print("CraftAdvisor: TSM has no auction house window here - is TSM on?") end
    HideOurs()                                    -- first: TSM remembers the scale of the game's window when it puts it away
    tab:Click()
end
local function GoBlizzard()
    if TsmOpen() then print("CraftAdvisor: TSM's window is open. Its own switch button leads to the game's window.") end
    HideOurs()
end
local function CloseAll()
    HideOurs()
    C_AuctionHouse.CloseAuctionHouse()
end

local function Footer()
    local inc, out = ns.GoldToday()
    local plan = ns.PlanLeft()
    win.gold:SetText(Money(GetMoney()))
    win.info:SetText(string.format("Budget for deals %s%s     today +%s / -%s", Money(ns.BudgetLeft()),
        plan > 0 and ("     plan " .. Money(plan)) or "", Money(inc), Money(out)))
    local m = CraftAdvisorDB.market and CraftAdvisorDB.market.latest
    local status, part, busy = "Market scan: " .. ns.AgoText(m and m.time), 0, false
    if ns.marketBusy then
        status, part, busy = string.format("Reading the scan: %d%%", math.floor(ns.marketProgress * 100)), ns.marketProgress, true
    elseif ns.scanRequested then
        local waited = time() - ns.scanRequestedAt
        status, part, busy = string.format("Scan: waiting for the server %d s, keep the auction house open", waited), math.min(1, waited / ns.SCAN_WAIT), true
    elseif TsmOpen() then
        status = status .. ".  TSM opened its window too: press TSM's switch button once and it stops doing that."
    end
    win.status:SetText(status)
    win.progress:SetWidth(math.max(1, W * part))
    if busy then win.progress:Show() else win.progress:Hide() end
    local cd = ns.MarketCooldown()
    win.scan.label:SetText(not busy and cd > 0 and string.format("Scan market (%d:%02d)", math.floor(cd / 60), cd % 60) or "Scan market")
    if busy then win.scan:Disable() else win.scan:Enable() end
    win.scan:SetAlpha(busy and 0.45 or 1)
end

local function CreateAHWindow()
    local w = CreateFrame("Frame", "CraftAdvisorAHFrame", UIParent)
    w:Hide()
    w:SetSize(W, H)
    w:SetFrameStrata("HIGH")
    w:SetFrameLevel(1000)          -- above TSM's window, below the game's popups
    w:SetClampedToScreen(true)
    w:EnableMouse(true)
    w:SetMovable(true)
    w:RegisterForDrag("LeftButton")
    local edge = w:CreateTexture(nil, "BACKGROUND", nil, -8)
    edge:SetPoint("TOPLEFT", -1, 1)
    edge:SetPoint("BOTTOMRIGHT", 1, -1)
    edge:SetColorTexture(unpack(C.line))
    Fill(w, C.bg)
    local pos = Settings().ahPos
    if type(pos) == "table" and pos[1] then w:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else w:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 36, -100) end
    w:SetScript("OnDragStart", function(self) if not InCombatLockdown() then self:StartMoving() end end)
    w:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, rel, x, y = self:GetPoint(1)
        Settings().ahPos = { point, rel, x, y }
    end)

    local top = Box(w, C.bar, W, 34)
    top:SetPoint("TOPLEFT", 0, 0)
    local title = Text(top, "GameFontNormal", 110)
    title:SetPoint("LEFT", 12, 0)
    title:SetText("CraftAdvisor")
    w.tabs = {}
    w.tabs.queue = FlatButton(top, "Trade queue", 110, 24, function() ns.SelectAHPage("queue") end)
    w.tabs.queue:SetPoint("LEFT", 126, 0)
    w.tabs.auctions = FlatButton(top, "My auctions", 110, 24, function() ns.SelectAHPage("auctions") end)
    w.tabs.auctions:SetPoint("LEFT", w.tabs.queue, "RIGHT", 4, 0)
    w.close = FlatButton(top, "X", 24, 24, CloseAll, "Closes the auction house.", false, "Close")
    w.close:SetPoint("RIGHT", -6, 0)
    w.wow = FlatButton(top, "WoW UI", 70, 24, GoBlizzard,
        "The game's own auction house window: browse, search and sell by hand. The green CraftAdvisor button leads back.")
    w.wow:SetPoint("RIGHT", w.close, "LEFT", -4, 0)
    w.tsm = FlatButton(top, "TSM", 50, 24, GoTsm, "TSM's auction house window. The green CraftAdvisor button leads back.")
    w.tsm:SetPoint("RIGHT", w.wow, "LEFT", -4, 0)
    w.gold = Text(top, "GameFontHighlight", 200, "RIGHT")
    w.gold:SetPoint("RIGHT", w.tsm, "LEFT", -12, 0)

    local foot = Box(w, C.bar, W, 44)
    foot:SetPoint("BOTTOMLEFT", 0, 0)
    w.progress = foot:CreateTexture(nil, "ARTWORK")
    w.progress:SetPoint("TOPLEFT", 0, 0)
    w.progress:SetSize(1, 3)
    w.progress:SetColorTexture(0.2, 0.8, 0.5, 1)
    w.info = Text(foot, "GameFontHighlightSmall", 460)
    w.info:SetPoint("TOPLEFT", 12, -8)
    w.status = Text(foot, "GameFontDisableSmall", 460)
    w.status:SetPoint("TOPLEFT", 12, -25)
    local set = FlatButton(foot, "Settings", 80, 26, function() ns.ToggleWindow() end, "CraftAdvisor's settings, profession scan and status.")
    set:SetPoint("RIGHT", -12, 0)
    local save = FlatButton(foot, "Save + Reload", 110, 26, function() ns.SaveAndReload() end,
        "Writes everything to disk so Claude can read it, then reloads. Then ask Claude for a plan.")
    save:SetPoint("RIGHT", set, "LEFT", -6, 0)
    w.scan = FlatButton(foot, "Scan market", 150, 26, function() ns.RequestMarketScan(); ns.TradeRefresh() end,
        "Full auction house scan (the server allows one every 15 min). Deals are found when it finishes.")
    w.scan:SetPoint("RIGHT", save, "LEFT", -6, 0)

    w.pages = { queue = CreateQueuePage(w), auctions = CreateAuctionsPage(w) }
    local elapsed = 0
    w:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < 0.5 then return end
        elapsed = 0
        if savedScale then PutAway() end     -- the game may have given its window a new scale in the meantime
        Footer()
    end)
    return w
end

-- called by Trade.lua whenever the queue changes
function ns.TradeRefresh()
    if not (win and win:IsShown()) then return end
    if TsmOpen() or TsmTab() then win.tsm:Show() else win.tsm:Hide() end
    win.pages[page].Refresh()
    Footer()
end

-- the way back to our window: above the game's window, or at the top of the screen while TSM's is open
local openerAt
local function PlaceOpener()
    local f = Blizzard()
    local at = f and not Away(f) and "game" or "screen"
    if openerAt == at then return end
    openerAt = at
    opener:ClearAllPoints()
    if at == "game" then opener:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", 0, 2) else opener:SetPoint("TOP", UIParent, "TOP", 0, -8) end
end
local function ShowOpener()
    if not opener then
        opener = FlatButton(UIParent, "CraftAdvisor", 110, 24, function() ShowOurs() end, "Opens CraftAdvisor's auction house window.", true)
        opener:SetFrameStrata("HIGH")
        opener:SetFrameLevel(1000)
        local elapsed = 0
        opener:SetScript("OnUpdate", function(_, dt)
            elapsed = elapsed + dt
            if elapsed >= 0.3 then elapsed = 0; PlaceOpener() end
        end)
    end
    PlaceOpener()
    opener:Show()
end

-- our window holds the secure Disenchant button, so it can't be shown or hidden in combat
function ShowOurs()
    if not ns.ahOpen then return print("CraftAdvisor: open the auction house first") end
    if InCombatLockdown() then return print("CraftAdvisor: the window can't open in combat - press its button after the fight") end
    hideLater = false
    if not win then
        local ok, w = pcall(CreateAHWindow)
        if not ok then return print("|cffff4444CraftAdvisor|r could not build its auction house window: " .. tostring(w)) end
        win = w
    end
    win:Show()
    local ok, err = pcall(ns.SelectAHPage, page)
    if not ok then
        win:Hide()
        return print("|cffff4444CraftAdvisor|r auction house window error: " .. tostring(err))
    end
    PutAway()
    if opener then opener:Hide() end
end
function HideOurs()
    BringBack()
    if win and win:IsShown() then
        if InCombatLockdown() then hideLater = true else win:Hide() end
    end
    if ns.ahOpen then ShowOpener() elseif opener then opener:Hide() end
end

-- /ca ah
function ns.ToggleAHWindow()
    if win and win:IsShown() then HideOurs() else ShowOurs() end
end

---------------------------------------------------------------------------
-- Events (loaded after MarketScan.lua and Trade.lua: ns.ahOpen and the budget are set first)
---------------------------------------------------------------------------
ns.On("AUCTION_HOUSE_SHOW", function()
    -- a moment later: by then the game has opened its window, and TSM has put it away if TSM opens first
    C_Timer.After(0.1, function()
        if not ns.ahOpen then return end
        if Settings().openFirst then ShowOurs() end
        if not (win and win:IsShown()) then ShowOpener() end   -- switched off, in combat or failed: the usual window stays
    end)
end)
ns.On("AUCTION_HOUSE_CLOSED", function() HideOurs() end)
ns.On("PLAYER_REGEN_ENABLED", function()
    if hideLater then hideLater = false; win:Hide() end
    if not (win and win:IsShown()) then BringBack() end
end)
ns.On("OWNED_AUCTIONS_UPDATED", function() if page == "auctions" then pcall(ns.TradeRefresh) end end)
ns.On("AUCTION_CANCELED", function()
    if page == "auctions" and win and win:IsShown() then C_Timer.After(0.5, AskOwned) end
end)
