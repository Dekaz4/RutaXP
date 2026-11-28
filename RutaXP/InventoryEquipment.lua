local _, ns = ...

-- Permanent proficiencies in Forever, including skills learnt later from a trainer.
local maxArmor = {MAGE=1, PRIEST=1, WARLOCK=1, DRUID=2, ROGUE=2,
    HUNTER=3, SHAMAN=3, PALADIN=4, WARRIOR=4}
local shieldUsers = {PALADIN=true, SHAMAN=true, WARRIOR=true}
local relicOwner = {[7]="PALADIN", [8]="DRUID", [9]="SHAMAN"}
local rangedUsers = {HUNTER=true, ROGUE=true, WARRIOR=true}
local casterWands = {MAGE=true, PRIEST=true, WARLOCK=true}
local weapons = {
    [0]={HUNTER=true, PALADIN=true, ROGUE=true, SHAMAN=true, WARRIOR=true}, -- one-handed axes
    [1]={HUNTER=true, PALADIN=true, SHAMAN=true, WARRIOR=true}, -- two-handed axes
    [2]=rangedUsers, [3]=rangedUsers, [16]=rangedUsers, [18]=rangedUsers, -- bows, guns, thrown, crossbows
    [4]={DRUID=true, PALADIN=true, PRIEST=true, ROGUE=true, SHAMAN=true, WARRIOR=true},
    [5]={DRUID=true, PALADIN=true, SHAMAN=true, WARRIOR=true}, -- two-handed maces
    [6]={DRUID=true, HUNTER=true, PALADIN=true, WARRIOR=true}, -- polearms
    [7]={HUNTER=true, MAGE=true, PALADIN=true, ROGUE=true, WARLOCK=true, WARRIOR=true},
    [8]={HUNTER=true, PALADIN=true, WARRIOR=true}, -- two-handed swords
    [10]={DRUID=true, HUNTER=true, MAGE=true, PRIEST=true, SHAMAN=true, WARLOCK=true, WARRIOR=true},
    [13]={DRUID=true, HUNTER=true, ROGUE=true, SHAMAN=true, WARRIOR=true}, -- fist weapons
    [15]={DRUID=true, HUNTER=true, MAGE=true, PRIEST=true, ROGUE=true, SHAMAN=true, WARLOCK=true, WARRIOR=true},
    [19]=casterWands,
}
local offhandWeaponUsers = {HUNTER=true, ROGUE=true, SHAMAN=true, WARRIOR=true}
local armorSlots = {INVTYPE_HEAD=1, INVTYPE_SHOULDER=3, INVTYPE_CHEST=5, INVTYPE_ROBE=5,
    INVTYPE_WAIST=6, INVTYPE_LEGS=7, INVTYPE_FEET=8, INVTYPE_WRIST=9, INVTYPE_HAND=10}

local professionTools = {
    [2901]=true, [5956]=true, [6219]=true, [7005]=true, -- mining, smithing, engineering, skinning
    [6206]=true, [12709]=true, [19727]=true, [19901]=true,
}

local function public(value)
    if not (issecretvalue and issecretvalue(value)) then return value end
end

local function read(fn, ...)
    if type(fn) ~= "function" then return end
    local ok, first, second = pcall(fn, ...)
    if ok then return public(first), public(second) end
end

local function cannotEquipType(row, class)
    local sub = row.subclassID
    if row.classID == 2 then
        return (weapons[sub] and not weapons[sub][class])
            or (row.equipLoc == "INVTYPE_WEAPONOFFHAND" and not offhandWeaponUsers[class])
    end
    if row.equipLoc == "INVTYPE_SHIELD" then return not shieldUsers[class] end
    if row.equipLoc == "INVTYPE_RELIC" then return relicOwner[sub] and relicOwner[sub] ~= class end
    return armorSlots[row.equipLoc] and sub and sub >= 1 and sub <= 4 and sub > maxArmor[class]
end

-- The native tooltip distinguishes a permanent race/class requirement from a temporary red
-- level, reputation or weapon-training requirement. Only cache complete item tooltips.
local tooltipFacts = {}
local function lineArgument(line, key, valueType)
    local value = public(line[key])
    if value ~= nil then return value end
    for _, arg in ipairs(public(line.args) or {}) do
        if public(arg.field) == key then return public(arg[valueType]) end
    end
end

local function inspectTooltip(link)
    if tooltipFacts[link] then return tooltipFacts[link] end
    local info = read(C_TooltipInfo and C_TooltipInfo.GetHyperlink, link)
    if not info or not public(info.lines) or #info.lines < 2 then return end
    local prefix = ITEM_CLASSES_ALLOWED and ITEM_CLASSES_ALLOWED:match("^(.-)%%")
    local lineType = Enum and Enum.TooltipDataLineType
    local requirement = Enum and Enum.TooltipDataUsageRequirementType
    local facts = {}
    for _, line in ipairs(info.lines) do
        local text, color, kind = public(line.leftText), public(line.leftColor), public(line.type)
        if GETTING_ITEM_INFO and text == GETTING_ITEM_INFO then return end
        if lineType and kind and (kind == lineType.ItemSpellTriggerLearn or kind == lineType.ItemSpellTriggerOnUse
            or kind == lineType.ItemSpellTriggerOnEquip or kind == lineType.ItemSpellTriggerOnProc
            or kind == lineType.ItemEnchantmentPermanent) then facts.effect = true end
        local raceClass = lineType and requirement and requirement.RaceClass ~= nil and kind and kind == lineType.UsageRequirement
            and lineArgument(line, "requirementType", "intVal") == requirement.RaceClass
        if raceClass or (prefix and prefix ~= "" and type(text) == "string" and text:sub(1, #prefix) == prefix) then
            local usable = lineArgument(line, "usable", "boolVal")
            if usable == false or (usable == nil and color and public(color.r) and public(color.g) and public(color.b)
                and color.r >= .9 and color.g < .3 and color.b < .3) then
                facts.restricted = true
            end
        end
    end
    tooltipFacts[link] = facts
    return facts
end

local function pendingAppearance(link, bound)
    local api = C_TransmogCollection
    if not api then return end
    local _, source = read(api.GetItemInfo, link)
    if not source or source <= 0 or read(api.PlayerHasTransmogItemModifiedAppearance, source) == true then return end
    local canCollect = bound and api.PlayerCanCollectSource or api.AccountCanCollectSource
    local loaded, eligible = read(canCollect, source)
    return loaded ~= true or eligible ~= false
end

-- Only plain poor/common armour in a single body slot can be ruled out this way.
-- Rings, weapons, sets, alternate stats and triggered effects need individual comparison.
local function inferiorArmor(row, link, facts)
    local slot = armorSlots[row.equipLoc]
    if not facts or facts.effect or not slot or row.classID ~= 4 or type(row.quality) ~= "number"
        or row.quality > 1 or row.bound ~= true then return end
    local equipped = read(GetInventoryItemLink, "player", slot)
    if not equipped or equipped == link then return end
    local spell = C_Item and C_Item.GetItemSpell or GetItemSpell
    if not spell or read(spell, link) then return end
    local stats = C_Item and C_Item.GetItemStats or GetItemStats
    local bagStats, wornStats = read(stats, link), read(stats, equipped)
    if not bagStats or not wornStats then return end
    local armor, wornArmor = public(bagStats.RESISTANCE0_NAME), public(wornStats.RESISTANCE0_NAME)
    if not armor or not wornArmor or wornArmor <= armor then return end
    for stat, value in pairs(bagStats) do
        if not public(stat) or type(public(value)) ~= "number" or type(public(wornStats[stat])) ~= "number"
            or wornStats[stat] < value then return end
    end
    return true
end

function ns.InventoryEquipmentAdvice(row)
    local kind = row.classID
    if kind == 1 or kind == 11 then return "keep", "Puede ampliar o especializar tus bolsas." end
    if kind == 19 then return "keep", "Puede servirte como equipo de profesión." end
    if kind ~= 2 and kind ~= 4 then return end
    local link = row.link or row.itemID
    if not link then return end
    if row.quality == 6 or row.quality == 7 or row.bindType == 7 or row.bindType == 8
        or (row.bindType == 9 and row.bound ~= true) then
        return "keep", "Es una pieza especial o puede servirle a otro personaje de tu cuenta."
    end
    if professionTools[row.itemID] or (kind == 2 and row.subclassID == 20) then
        return "keep", "Puede servirte como herramienta de profesión."
    end
    if (kind == 4 and row.subclassID == 5) or read(C_Item and C_Item.IsCosmeticItem, link) then
        return "keep", "Es una pieza cosmética."
    end
    local _, class = read(UnitClass, "player")
    if not maxArmor[class] then return end
    local reason
    if cannotEquipType(row, class) then
        reason = "Tu clase no puede aprender a equipar este tipo de objeto."
    else
        local facts = inspectTooltip(link)
        if facts and facts.restricted then
            reason = "El juego restringe esta pieza a otras clases o razas."
        elseif inferiorArmor(row, link, facts) then
            reason = "Tu pieza equipada tiene más armadura y cubre sus estadísticas."
        end
    end
    if reason then
        if pendingAppearance(link, row.bound) then return "keep", "Todavía puedes aprender su apariencia." end
        return "sell", reason
    end
    local level = read(UnitLevel, "player")
    if level and row.minLevel and row.minLevel > level then
        return "keep", "Podrás comparar esta pieza cuando alcances su nivel."
    end
    return nil
end
