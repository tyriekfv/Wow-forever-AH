-- CraftAdvisor: gold ledger. Every change of the character's money is recorded with where it
-- happened (AH, vendor, mail, trade, taxi, other) and, for actions done through the trade
-- queue (Trade.lua), what it was for (snipe, de, vendor flip, plan buy, deposit).
-- CraftAdvisorDB.gold = {
--   log  = { { t, char, d (copper, + earned / - spent), bal, ctx, tag?, id? } },   -- last 20000
--   days = { ["<char>|YYYY-MM-DD"] = { inc, out } },                              -- per day, kept forever
--   last = { [char] = money at the last logout },                                  -- for changes made while offline
-- }
local _, ns = ...

local LOG_MAX = 20000
local ctx = { merchant = false, mail = false, trade = false, taxi = false }
local lastMoney = nil
ns.session = { start = nil, inc = 0, out = 0 }

-- Trade.lua calls this right before an action, so the money change that follows gets its purpose
local pendingTag = nil
function ns.LedgerTag(tag, id, seconds)
    pendingTag = { tag = tag, id = id, untilT = GetTime() + (seconds or 8) }
end

local function G()
    local g = CraftAdvisorDB.gold
    if type(g) ~= "table" then g = {}; CraftAdvisorDB.gold = g end
    g.log = g.log or {}; g.days = g.days or {}; g.last = g.last or {}
    return g
end

local function Ctx()
    if ns.ahOpen then return "ah" end
    if ctx.merchant then return "vendor" end
    if ctx.mail then return "mail" end
    if ctx.trade then return "trade" end
    if ctx.taxi then return "taxi" end
    return "other"
end

local function DayKey(t) return (ns.charKey or "?") .. "|" .. date("%Y-%m-%d", t) end

local function Record(delta, where)
    local g, now = G(), time()
    local e = { t = now, char = ns.charKey, d = delta, bal = GetMoney(), ctx = where or Ctx() }
    if pendingTag and GetTime() <= pendingTag.untilT then e.tag, e.id = pendingTag.tag, pendingTag.id end
    table.insert(g.log, e)
    while #g.log > LOG_MAX do table.remove(g.log, 1) end
    local k = DayKey(now)
    local day = g.days[k] or { inc = 0, out = 0 }
    if delta > 0 then day.inc = day.inc + delta else day.out = day.out - delta end
    g.days[k] = day
    if where ~= "offline" then
        if delta > 0 then ns.session.inc = ns.session.inc + delta else ns.session.out = ns.session.out - delta end
    end
    if ns.OnMoneyRecorded then pcall(ns.OnMoneyRecorded, e) end
end

-- today's totals for this character: earned, spent
function ns.GoldToday()
    local d = G().days[DayKey(time())]
    return d and d.inc or 0, d and d.out or 0
end

ns.On("PLAYER_LOGIN", function()
    lastMoney = GetMoney()
    ns.session.start = time()
    local g = G()
    local before = g.last[ns.charKey]
    -- gold that changed while the addon wasn't watching (another addon off, a crash before logout)
    if before and before ~= lastMoney then Record(lastMoney - before, "offline") end
end)
ns.On("PLAYER_LOGOUT", function() if ns.charKey then G().last[ns.charKey] = GetMoney() end end)
ns.On("PLAYER_MONEY", function()
    local m = GetMoney()
    if lastMoney and m ~= lastMoney then Record(m - lastMoney) end
    lastMoney = m
    G().last[ns.charKey] = m
end)
ns.On("MERCHANT_SHOW", function() ctx.merchant = true end)
ns.On("MERCHANT_CLOSED", function() ctx.merchant = false end)
ns.On("MAIL_SHOW", function() ctx.mail = true end)
ns.On("MAIL_CLOSED", function() ctx.mail = false end)
ns.On("TRADE_SHOW", function() ctx.trade = true end)
ns.On("TRADE_CLOSED", function() ctx.trade = false end)
ns.On("TAXIMAP_OPENED", function() ctx.taxi = true end)
ns.On("TAXIMAP_CLOSED", function() ctx.taxi = false end)
