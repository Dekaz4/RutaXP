local _, ns = ...

local professions = {
    [40] = "Venenos", [129] = "Primeros auxilios", [164] = "Herrería", [165] = "Peletería",
    [171] = "Alquimia", [182] = "Herboristería", [185] = "Cocina", [186] = "Minería",
    [197] = "Sastrería", [202] = "Ingeniería", [333] = "Encantamiento", [356] = "Pesca",
    [393] = "Desuello",
}

local recipeSkill = {165, 197, 202, 164, 185, 171, 129, 333, 356}
local mana = {DRUID=true, HUNTER=true, MAGE=true, PALADIN=true, PRIEST=true, SHAMAN=true, WARLOCK=true}
local rage = {DRUID=true, WARRIOR=true}
local energy = {DRUID=true, ROGUE=true}
local ranged = {HUNTER=true, ROGUE=true, WARRIOR=true}

local supplies = {}
local function register(ids, users, keepReason, sellReason)
    local rule = {users=users, keep=keepReason, sell=sellReason}
    for _, id in ipairs(ids) do supplies[id] = rule end
end

-- Identify effects by item ID. Food and drinks share a subclass, and several
-- different effects share the same localized potion name.
register({
    2455, 3385, 3827, 6149, 13443, 13444, 17351, 17352, 18841, 282013, 287968, 287969,
    159, 1179, 1205, 1645, 1708, 2136, 2288, 3772, 5350, 8077, 8078, 8079, 8766, 287964,
}, mana, "Recupera el maná de tu personaje.", "Solo restaura maná y tu clase no usa maná.")
register({5631, 5633, 13442}, rage, "Tu clase puede usar esta poción de ira.",
    "Esta poción de ira es para guerreros y druidas.")
register({7676}, energy, "Recupera la energía de tu personaje.", "El té de cardo es para pícaros y druidas.")
register({
    118, 858, 929, 1710, 3928, 4596, 13446, 18839, 282011,
    2456, 12190, 18253, 20002, 274935,
    5509, 5510, 5511, 5512, 9421, 19004, 19005, 19006, 19007, 19008, 19009,
    19010, 19011, 19012, 19013,
}, nil, "Puedes usarlo para recuperar salud.")

local function classReagents(class, ids)
    register(ids, {[class]=true}, "Lo usan las habilidades de tu clase.", "Es un suministro de otra clase.")
end
classReagents("ROGUE", {
    2892, 2893, 3775, 3776, 5140, 5237, 5530, 6947, 6949, 6950, 6951, 8926, 8927,
    8928, 8984, 8985, 9186, 10918, 10920, 10921, 10922, 20844,
})
classReagents("DRUID", {17021, 17026, 17034, 17035, 17036, 17037, 17038})
classReagents("MAGE", {17020, 17031, 17032})
classReagents("PALADIN", {17033, 21177})
classReagents("PRIEST", {17028, 17029})
classReagents("SHAMAN", {17030})
classReagents("WARLOCK", {5565, 6265, 16583})

local firstAidBandages = {
    [1251]=true, [2581]=true, [3530]=true, [3531]=true, [6450]=true, [6451]=true,
    [8544]=true, [8545]=true, [14529]=true, [14530]=true,
}

local function public(value)
    return not issecretvalue or not issecretvalue(value)
end

local function playerClass()
    if not UnitClass then return end
    local ok, _, class = pcall(UnitClass, "player")
    if ok and public(class) and (mana[class] or class == "WARRIOR" or class == "ROGUE") then return class end
end

local function professionRank(id)
    if ns.GetProfessionRank then return ns:GetProfessionRank(id) end
end

-- Only use the client's localized "Already known" marker from the actual bag
-- item. IsUsableItem also fails on low-level characters who could learn it later.
local function knownRecipe(row)
    if not (C_TooltipInfo and C_TooltipInfo.GetBagItem and ITEM_SPELL_KNOWN and row.bag and row.slot) then return end
    local ok, info = pcall(C_TooltipInfo.GetBagItem, row.bag, row.slot)
    if not ok or not public(info) or type(info) ~= "table" or not public(info.lines) or type(info.lines) ~= "table" then return end
    for _, line in ipairs(info.lines) do
        if public(line) and type(line) == "table" and public(line.leftText) and line.leftText == ITEM_SPELL_KNOWN then
            return true
        end
    end
end

local function professionAdvice(skill, positive, negative)
    local rank = professionRank(skill)
    if rank and rank > 0 then return "keep", positive .. professions[skill] .. "." end
    if rank == 0 then return "sell", negative .. professions[skill] .. "." end
end

-- Restrict a sale based solely on recipes to raw trade goods. A usable potion,
-- a piece of equipment, an explosive or a device can also be a crafting input.
local rawTradeSubclasses = {[5]=true, [6]=true, [7]=true, [8]=true, [9]=true, [10]=true, [12]=true}

function ns.InventorySuppliesAdvice(row)
    local id = row.itemID
    if not id or row.classID == nil then return end
    if row.classID == 9 then
        if knownRecipe(row) then return "sell", "Ya has aprendido esta receta." end
        local skill = recipeSkill[row.subclassID]
        if skill then return professionAdvice(skill, "Es una receta de tu oficio de ", "No tienes el oficio de ") end
        return
    end

    local rule = supplies[id]
    if rule and not rule.users then return "keep", rule.keep end
    local ammo = row.classID == 6 and (row.subclassID == 2 or row.subclassID == 3)
    local meat = row.classID == 7 and row.subclassID == 8
    local class = (rule or ammo or meat) and playerClass()
    if rule and rule.users[class] then return "keep", rule.keep end
    if ammo and ranged[class] then return "keep", "Tu clase puede disparar esta munición." end

    local skills = ns.InventoryCraftingMaterials and ns.InventoryCraftingMaterials[id]
    if skills then
        local unknown = false
        for _, skill in ipairs(skills) do
            local rank = professionRank(skill)
            if rank and rank > 0 then return "keep", "Es un ingrediente de " .. professions[skill] .. "." end
            if rank == nil then unknown = true end
        end
        if unknown then return "review", "Falta comprobar las profesiones que usan este ingrediente." end
        if row.classID == 7 and rawTradeSubclasses[row.subclassID] then
            if meat and (not class or class == "HUNTER") then
                return "review", "Esta carne también puede servir de alimento para mascotas."
            end
            return "sell", "Tus profesiones actuales no usan esta materia prima."
        end
    end

    if rule and class then return "sell", rule.sell end
    if ammo and class then return "sell", "Tu clase no usa arcos, ballestas ni armas de fuego." end
    if firstAidBandages[id] then
        return professionAdvice(129, "Puedes aprovechar esta venda con ", "Esta venda requiere ")
    end
    if row.classID == 0 and row.subclassID == 5 then return "review", "Comprueba el efecto de este alimento o bebida." end
end
