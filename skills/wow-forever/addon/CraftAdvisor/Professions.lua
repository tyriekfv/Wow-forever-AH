-- CraftAdvisor: known recipes, scanned only by the "Scan professions" button / /ca update (modern profession window)
local _, ns = ...
local Char = ns.Char

---------------------------------------------------------------------------
-- Professions
---------------------------------------------------------------------------
-- Modern profession window (WoW Forever uses this, like Mastercraft's ScanModern)
local DIFFICULTY = { [0] = "optimal", "medium", "easy", "trivial" }

local function ScanModern()
    local T = C_TradeSkillUI
    if (T.IsTradeSkillLinked and T.IsTradeSkillLinked()) or (T.IsTradeSkillGuild and T.IsTradeSkillGuild()) then return end
    local base = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
    local prof = base and base.professionName
    if not prof or prof == "" then return end
    local recipes = {}
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
        local info = T.GetRecipeInfo(id)
        if info and info.name and info.learned then
            local r = { id = id, name = info.name, difficulty = DIFFICULTY[info.relativeDifficulty], reagents = {},
                        minMade = 1, maxMade = 1 }
            local schematic = T.GetRecipeSchematic and T.GetRecipeSchematic(id, false)
            if schematic then
                r.output = schematic.outputItemID
                if schematic.quantityMin and schematic.quantityMin > 0 then r.minMade = schematic.quantityMin end
                r.maxMade = (schematic.quantityMax and schematic.quantityMax > 0) and schematic.quantityMax or r.minMade
                for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
                    local basic = not Enum.CraftingReagentType or slot.reagentType == Enum.CraftingReagentType.Basic
                    local reagent = slot.reagents and slot.reagents[1]
                    if basic and reagent and reagent.itemID then
                        table.insert(r.reagents, { id = reagent.itemID, qty = slot.quantityRequired or 1 })
                    end
                end
            end
            if T.GetRecipeCooldown then
                local ok, cd = pcall(T.GetRecipeCooldown, id)
                if ok then r.cooldown = cd end
            end
            table.insert(recipes, r)
        end
    end
    if #recipes == 0 then return end
    -- skill level: the child profession line has it on modern clients
    local rank, maxRank = base.skillLevel, base.maxSkillLevel
    if T.GetChildProfessionInfo then
        local ok, child = pcall(T.GetChildProfessionInfo)
        if ok and child and child.skillLevel and child.skillLevel > 0 then rank, maxRank = child.skillLevel, child.maxSkillLevel end
    end
    Char().professions[prof] = { rank = rank, maxRank = maxRank, recipes = recipes, scanned = time() }
    print(string.format("|cff33ff99CraftAdvisor|r scanned %s: %d recipes", prof, #recipes))
    return true
end

---------------------------------------------------------------------------
-- /ca update: open every profession window in turn, scan it, close it,
-- then offer a reload so the game writes the data to disk.
-- (Bank and auction house need their NPC, so those can't be opened from here.)
---------------------------------------------------------------------------
local function ProfessionLines()
    local lines = {}
    if not (GetProfessions and GetProfessionInfo) then return lines end
    local idx = { GetProfessions() }
    for i = 1, 6 do
        if idx[i] then
            local name, _, _, _, _, _, line = GetProfessionInfo(idx[i])
            if line and line ~= 356 then -- 356 = Fishing, no recipe window
                table.insert(lines, { line = line, name = name })
            end
        end
    end
    return lines
end

local function FinishUpdate(scanned)
    ns.updating = false
    pcall(ns.ScanInventory)
    pcall(ns.RefreshPrices)
    print(string.format("|cff33ff99CraftAdvisor|r update done: %d profession(s) scanned.", scanned))
    print("Bank / AH prices: open the bank and do an Auctionator scan yourself if they are stale.")
    StaticPopup_Show("CRAFTADVISOR_SAVE")
end

function ns.UpdateAll()
    local T = C_TradeSkillUI
    if ns.updating then return print("CraftAdvisor: update already running") end
    if InCombatLockdown() then return print("CraftAdvisor: not in combat") end
    if not (T and T.OpenTradeSkill) then
        return print("CraftAdvisor: this client can't open professions from an addon - open them by hand")
    end
    local queue = ProfessionLines()
    if #queue == 0 then FinishUpdate(0) return end
    ns.updating = true
    local scanned, i = 0, 0

    local function Next()
        i = i + 1
        ns.profIndex, ns.profTotal = math.min(i, #queue), #queue
        local p = queue[i]
        if not p then
            if T.CloseTradeSkill then pcall(T.CloseTradeSkill) end
            return FinishUpdate(scanned)
        end
        if not pcall(T.OpenTradeSkill, p.line) then return Next() end
        local tries = 0
        local function Wait()
            tries = tries + 1
            local base = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
            local ready = base and (base.professionID == p.line or base.professionName == p.name)
                and #(T.GetAllRecipeIDs() or {}) > 0
            if ready then
                local ok, res = pcall(ScanModern)
                if ok and res then scanned = scanned + 1 end
            end
            if ready or tries >= 16 then -- ~4 s max per profession (gathering ones have no recipes)
                if T.CloseTradeSkill then pcall(T.CloseTradeSkill) end
                C_Timer.After(0.3, Next)
            else
                C_Timer.After(0.25, Wait)
            end
        end
        C_Timer.After(0.25, Wait)
    end
    print("|cff33ff99CraftAdvisor|r updating " .. #queue .. " profession(s)...")
    Next()
end
