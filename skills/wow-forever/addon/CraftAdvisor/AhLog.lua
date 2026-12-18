-- CraftAdvisor: own AH actions, logged live. Passive post-hooks (hooksecurefunc) on calls the USER makes:
-- nothing here calls the AH or the mailbox by itself.
-- CraftAdvisorDB.ahLog = { { t, char, kind, id?, item?, qty?, unit?, price? (total copper),
--   bid?, deposit?, duration?, auction?, ok? (server confirmed), from?, subject? } }
-- kind: posted | cancelled | bought (commodity, exact) | buyout (gear buyout/bid) | mailMoney | mailItem
local _, ns = ...
local ItemIDFromLink, NameFromLink = ns.ItemIDFromLink, ns.NameFromLink
local owned = ns.owned

local function AhLog(e)
    CraftAdvisorDB.ahLog = CraftAdvisorDB.ahLog or {}
    local log = CraftAdvisorDB.ahLog
    e.t = e.t or time(); e.char = ns.charKey
    table.insert(log, e)
    while #log > 5000 do table.remove(log, 1) end
    return e
end

local function LocInfo(loc)   -- ItemLocation -> itemID, name
    if not (C_Item and loc) then return nil, nil end
    local okI, id = pcall(C_Item.GetItemID, loc)
    local okL, link = pcall(C_Item.GetItemLink, loc)
    return okI and id or nil, okL and NameFromLink(link) or nil
end

local lastPosts = {}   -- recent "posted" entries still waiting for their auctionID
local function ReadOwned()
    if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then return end
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if a and a.auctionID then
            local o = { id = a.itemKey and a.itemKey.itemID, item = NameFromLink(a.itemLink), qty = a.quantity, buyout = a.buyoutAmount, bid = a.bidAmount }
            owned[a.auctionID] = o
            if ns.live.busy then ns.LiveAdd(o.id) end   -- Refresh my items: own auctions join the running pass
            for _, p in ipairs(lastPosts) do   -- fill a post whose item we couldn't read at post time
                if p.auction == a.auctionID then p.id = p.id or o.id; p.item = p.item or o.item end
            end
        end
    end
end

local pendingCancel, pendingBuy, quote = {}, nil, nil
local hooked = false
-- post-hook that can never raise a Lua error at the user (the original call has already run)
local function HookSafe(a, b, c)
    if c then hooksecurefunc(a, b, function(...) pcall(c, ...) end)
    else hooksecurefunc(a, function(...) pcall(b, ...) end) end
end
local function HookActions()
    if hooked then return end
    hooked = true
    if C_AuctionHouse then
        if C_AuctionHouse.PostItem then
            HookSafe(C_AuctionHouse, "PostItem", function(loc, duration, qty, bid, buyout)
                local id, name = LocInfo(loc)
                local okD, dep = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration, qty)
                local e = AhLog({ kind = "posted", id = id, item = name, qty = qty, unit = buyout, price = buyout and qty and buyout * qty,
                    bid = bid, duration = duration, deposit = okD and dep or nil })
                table.insert(lastPosts, e); if #lastPosts > 20 then table.remove(lastPosts, 1) end
            end)
        end
        if C_AuctionHouse.PostCommodity then
            HookSafe(C_AuctionHouse, "PostCommodity", function(loc, duration, qty, unitPrice)
                local id, name = LocInfo(loc)
                local okD, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, duration, qty)
                local e = AhLog({ kind = "posted", id = id, item = name, qty = qty, unit = unitPrice, price = unitPrice and qty and unitPrice * qty,
                    duration = duration, deposit = okD and dep or nil })
                table.insert(lastPosts, e); if #lastPosts > 20 then table.remove(lastPosts, 1) end
            end)
        end
        if C_AuctionHouse.CancelAuction then
            HookSafe(C_AuctionHouse, "CancelAuction", function(auctionID)
                local o = owned[auctionID] or {}
                pendingCancel[auctionID] = AhLog({ kind = "cancelled", auction = auctionID, id = o.id, item = o.item, qty = o.qty,
                    unit = o.buyout, price = o.buyout and o.qty and o.buyout * o.qty })
            end)
        end
        if C_AuctionHouse.ConfirmCommoditiesPurchase then
            HookSafe(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, qty)
                pendingBuy = { kind = "bought", id = itemID, qty = qty, unit = quote and quote.unit, price = quote and quote.total }
            end)
        end
        if C_AuctionHouse.PlaceBid then
            HookSafe(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
                local e = { kind = "buyout", auction = auctionID, price = amount }
                if C_AuctionHouse.GetAuctionInfoByID then
                    local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
                    if ok and type(info) == "table" then
                        e.id = info.itemKey and info.itemKey.itemID; e.item = NameFromLink(info.itemLink); e.qty = info.quantity
                        e.bidOnly = info.buyoutAmount and amount < info.buyoutAmount or nil
                    end
                end
                AhLog(e)
            end)
        end
    end
    -- taking gold / items out of the mailbox (any mail: AH, players, COD)
    local function MailFrom(i) local _, _, sender, subject = GetInboxHeaderInfo(i); return sender, subject end
    local function LogMoney(i)
        local _, _, sender, subject, money = GetInboxHeaderInfo(i)
        if money and money > 0 then AhLog({ kind = "mailMoney", price = money, from = sender, subject = subject }) end
    end
    local function LogItem(i, a)
        local link = GetInboxItemLink and GetInboxItemLink(i, a)
        if not link then return end
        local r = { GetInboxItem(i, a) }
        local sender, subject = MailFrom(i)
        AhLog({ kind = "mailItem", id = ItemIDFromLink(link), item = NameFromLink(link), qty = (#r >= 6 and r[4]) or r[3], from = sender, subject = subject })
    end
    if TakeInboxMoney then HookSafe("TakeInboxMoney", function(i) pcall(LogMoney, i) end) end
    if TakeInboxItem then HookSafe("TakeInboxItem", function(i, a) pcall(LogItem, i, a) end) end
    if AutoLootMailItem then
        HookSafe("AutoLootMailItem", function(i)
            pcall(LogMoney, i)
            for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do pcall(LogItem, i, a) end
        end)
    end
end

---------------------------------------------------------------------------
-- Events: server confirmations for the hooked actions
---------------------------------------------------------------------------
ns.On("PLAYER_LOGIN", function() pcall(HookActions) end)
ns.On("OWNED_AUCTIONS_UPDATED", function() pcall(ReadOwned) end)
ns.On("AUCTION_HOUSE_AUCTION_CREATED", function(_, auctionID)
    -- auctionID of our newest post: attach it to the oldest post still waiting for one
    for _, p in ipairs(lastPosts) do if not p.auction then p.auction = auctionID; p.ok = true; break end end
end)
ns.On("AUCTION_CANCELED", function(_, auctionID)
    local e = auctionID and pendingCancel[auctionID]
    if e then e.ok = true; pendingCancel[auctionID] = nil end
end)
ns.On("COMMODITY_PRICE_UPDATED", function(_, unit, total) quote = { unit = unit, total = total } end)
ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
    if pendingBuy then pendingBuy.ok = true; AhLog(pendingBuy); pendingBuy = nil end
end)
ns.On("COMMODITY_PURCHASE_FAILED", function() pendingBuy = nil end)
