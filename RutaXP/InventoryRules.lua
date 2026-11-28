local _, ns = ...
local inventory = {}
ns.Inventory = inventory

inventory.categoryLabels = {
    quest = "Misión", equipment = "Equipo", material = "Materiales",
    consumable = "Consumibles", misc = "Otros", junk = "Grises",
}
inventory.adviceLabels = {
    keep = "Tener", review = "Tener", sell = "Vender", discard = "Tirar",
}

local function public(value)
    if not (issecretvalue and issecretvalue(value)) then return value end
end

local function read(api, ...)
    if type(api) ~= "function" then return nil end
    local ok, value = pcall(api, ...)
    if ok then return public(value) end
end

function inventory:IsProtected(id)
    local options = ns.char and ns.char.inventory
    return type(options) == "table" and type(options.protected) == "table" and options.protected[id] == true
end

function inventory:SetProtected(id, enabled)
    if not ns.char or type(id) ~= "number" or id < 1 or id ~= math.floor(id) then return end
    if type(ns.char.inventory) ~= "table" then ns.char.inventory = {} end
    local options = ns.char.inventory
    if type(options.protected) ~= "table" then options.protected = {} end
    options.protected[id] = enabled == true or nil
end

-- Build the quest-to-item lookup from the guides actually loaded by this client.
-- The reverse list in each chapter also covers unaccepted quests and manual errands.
local indexed = setmetatable({}, {__mode = "k"})
local itemsByQuest = {}

local function addReference(byItem, guide, stepIndex, step, goal, rawID)
    local id = tonumber(rawID)
    if not id or id <= 0 then return end
    local quest = goal.quest or goal.questID or goal.detourQuest
    if quest and not guide.temporary and not guide.recovery then
        local items = itemsByQuest[quest] or {}
        itemsByQuest[quest] = items
        items[id] = true
    end
    local refs = byItem[id] or {}
    byItem[id] = refs
    refs[#refs + 1] = {step = stepIndex, quest = quest, title = goal.title or step.title,
        stepOnly = step.only, goalOnly = goal.only}
end

local function indexGuide(guide)
    if indexed[guide] then return indexed[guide] end
    local byItem = {}
    for si, step in ipairs(guide.steps or {}) do
        for _, goal in ipairs(step.goals or {step}) do
            if goal.item then addReference(byItem, guide, si, step, goal, goal.item) end
            if goal.starterItem and goal.starterItem ~= goal.item then
                addReference(byItem, guide, si, step, goal, goal.starterItem)
            end
            if goal.detourItems then
                for id in pairs(goal.detourItems) do addReference(byItem, guide, si, step, goal, id) end
            end
        end
    end
    indexed[guide] = byItem
    return byItem
end

local function objectiveName(text)
    if type(text) ~= "string" then return end
    return text:match("^%s*(.-)%s*:%s*%d+%s*/%s*%d+%s*$")
        or text:match("^%s*%d+%s*/%s*%d+%s+(.+)$")
end

local journal
local function readJournal()
    local context = {byID = {}, byName = {}, readable = false}
    local api = C_QuestLog
    local entries = read(api and api.GetNumQuestLogEntries)
    if type(entries) ~= "number" or not api.GetInfo then return context end
    context.readable = true
    for i = 1, entries do
        local info = read(api.GetInfo, i)
        if not info then
            context.readable = false
        elseif public(info.isHeader) == false then
            local quest = public(info.questID)
            if type(quest) == "number" and quest > 0 then
                local title = public(info.title) or ("Misión " .. quest)
                for id in pairs(itemsByQuest[quest] or {}) do context.byID[id] = title end
                local link = read(GetQuestLogSpecialItemInfo, i)
                local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
                if id then context.byID[id] = title end
                local objectives = read(api.GetQuestObjectives, quest)
                for _, obj in ipairs(objectives or {}) do
                    if public(obj) and public(obj.type) == "item" then
                        local item = public(obj.itemID) or public(obj.objectID)
                        local name = objectiveName(public(obj.text))
                        if type(item) == "number" and item > 0 then context.byID[item] = title end
                        if name then context.byName[name] = title end
                    end
                end
            else
                context.readable = false
            end
        elseif public(info.isHeader) ~= true then
            context.readable = false
        end
    end
    return context
end

local function context()
    if not journal then
        for _, id in ipairs(ns.order or {}) do
            local chapter = ns.guides[id]
            if chapter and not chapter.temporary and not chapter.recovery then indexGuide(chapter) end
        end
        journal = readJournal()
    end
    local guide, _, state
    if ns.GetCurrent then guide, _, state = ns:GetCurrent() end
    return journal, guide and indexGuide(guide), state and state.cursor or 1
end

if CreateFrame then
    local events = CreateFrame("Frame")
    for _, event in ipairs({"PLAYER_ENTERING_WORLD", "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_TURNED_IN"}) do
        events:RegisterEvent(event)
    end
    events:SetScript("OnEvent", function() journal = nil end)
end

local function guideNeed(refs, id, cursor)
    for _, ref in ipairs(refs and refs[id] or {}) do
        if ref.step >= cursor and (not ref.quest or not ns.IsQuestDelivered or not ns:IsQuestDelivered(ref.quest))
            and (not ref.stepOnly or ns:MatchesConditions(ref.stepOnly))
            and (not ref.goalOnly or ns:MatchesConditions(ref.goalOnly)) then
            return ref.title or "tu ruta"
        end
    end
end

local function bagSlot(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        return read(C_Container.GetContainerItemInfo, bag, slot)
    end
    if not GetContainerItemInfo then return end
    local ok, icon, count, locked, quality, readable, loot, link, _, noValue, id, bound = pcall(GetContainerItemInfo, bag, slot)
    if ok and public(icon) then
        return {iconFileID = icon, stackCount = count, isLocked = locked, quality = quality,
            isReadable = readable, hasLoot = loot, hyperlink = link, hasNoValue = noValue, itemID = id, isBound = bound}
    end
end

local function questFlags(bag, slot)
    local fn = C_Container and C_Container.GetContainerItemQuestInfo or GetContainerItemQuestInfo
    if not fn then return end
    local ok, info, id, active = pcall(fn, bag, slot)
    if not ok then return end
    if type(public(info)) == "table" then
        id, active, info = info.questID, info.isActive, info.isQuestItem
    end
    if public(info) or public(active) or (type(public(id)) == "number" and id > 0) then return true end
    if public(info) == false then return false end
end

local function itemDetails(row)
    local fn = C_Item and C_Item.GetItemInfo or GetItemInfo
    if not fn or not row.itemID then return end
    local ok, name, link, quality, _, _, _, _, _, _, icon, price, class, subclass, bind, _, _, reagent = pcall(fn, row.link or row.itemID)
    if not ok or not public(name) then return end
    row.name, row.link = name, row.link or public(link)
    row.quality, row.icon = public(quality) or row.quality, row.icon or public(icon)
    row.vendorPrice = public(price)
    row.classID, row.subclassID, row.bindType = public(class), public(subclass), public(bind)
    row.reagent = public(reagent)
end

local categories = {
    [0] = "consumable", [1] = "equipment", [2] = "equipment", [3] = "material", [4] = "equipment",
    [5] = "material", [6] = "consumable", [7] = "material", [8] = "material", [11] = "equipment",
    [12] = "quest", [13] = "quest", [19] = "equipment",
}

-- Mana-only potions, including PvP draughts and Forever variants with their own item IDs.
local manaOnlyPotions = {
    [2455] = true, [3385] = true, [3827] = true,
    [6149] = true, [13443] = true, [13444] = true,
    [17351] = true, [17352] = true, [18841] = true,
    [282013] = true, [287968] = true, [287969] = true,
}

local function advise(row, log, refs, cursor)
    local needed = log.byID[row.itemID] or log.byName[row.name]
    local quest = needed or row.questItem or row.classID == 12 or row.bindType == 4
    local future = guideNeed(refs, row.itemID, cursor)
    local greyJunk = row.quality == 0 and row.classID == 15 and row.subclassID == 0
    row.category = (quest or future) and "quest" or row.reagent and "material" or categories[row.classID]
        or (greyJunk and "junk" or "misc")
    if row.isProtected then return "keep", "Lo has protegido para este personaje." end
    if needed then return "keep", "Tu diario lo necesita para «" .. needed .. "»." end
    if quest then return "keep", "El juego lo marca como objeto de misión o de inicio de misión." end
    if future then return "keep", "Lo usarás en la guía activa para «" .. future .. "»." end
    if row.itemID == 6948 then return "keep", "Piedra de hogar para volver a tu posada." end
    if row.classID == 13 then return "keep", "Es una llave." end
    if row.hasLoot or row.isReadable then return "review", "Ábrelo o lee su contenido antes de decidir." end
    if row.classID == 0 and manaOnlyPotions[row.itemID] and UnitClass and log.readable and (row.vendorPrice or 0) > 0 then
        local _, class = UnitClass("player")
        if class == "ROGUE" or class == "WARRIOR" then
            return "sell", "Solo restaura maná y tu clase no usa maná."
        end
    end
    if row.category == "material" then return "review", "Puede servir para una receta o venderse en subasta." end
    if row.category == "equipment" then return "review", "Compara su uso y sus estadísticas antes de soltarlo." end
    if row.category == "consumable" then return "review", "Puede usarse mientras juegas." end
    if not row.name or not row.classID or row.vendorPrice == nil or row.quality == nil then
        return "review", "Faltan datos del objeto."
    end
    if greyJunk and row.isLocked == false and row.hasLoot == false and row.isReadable == false
        and row.questItem == false and log.readable then
        local quote = row.bound ~= true and ns.GetInventoryDisplayQuote
            and ns:GetInventoryDisplayQuote(row.link or row.itemID, row.bag, row.slot)
        local age = quote and quote.seenAt and type(time) == "function" and time() - quote.seenAt
        local recent = age and age >= 0 and age < 1800
        if quote and quote.unitPrice and quote.unitPrice > row.vendorPrice then
            if quote.reference then return "review", "Su valor de mercado estimado supera lo que paga el mercader." end
            return "review", "La última compra directa en subasta supera el precio del mercader."
        end
        if recent and quote.hasListings and not quote.unitPrice then
            return "review", "Hay pujas en subasta, aunque no se ofrece compra directa."
        end
        if row.vendorPrice > 0 then return "sell", "Es gris y el mercader paga por él." end
        if row.bound ~= true and not (recent and not quote.reference and quote.hasListings == false) then
            return "review", "El mercader no paga por él. Comprueba su precio de subasta antes de tirarlo."
        end
        return "discard", "Gris sin uso conocido ni precio de mercader. Puedes tirarlo si necesitas espacio."
    end
    return "review", "Comprueba su uso o su valor antes de soltarlo."
end

local function readSlot(bag, slot, log, refs, cursor)
    local info = bagSlot(bag, slot)
    if type(info) ~= "table" then return end
    local link = public(info.hyperlink)
    local id = public(info.itemID)
    if not id and type(link) == "string" then id = tonumber(link:match("item:(%d+)")) end
    local row = {
        bag = bag, slot = slot, itemID = id, link = link, name = public(info.itemName), icon = public(info.iconFileID),
        count = public(info.stackCount) or 1, quality = public(info.quality), bound = public(info.isBound),
        isProtected = inventory:IsProtected(id), questItem = questFlags(bag, slot),
        isLocked = public(info.isLocked), hasLoot = public(info.hasLoot), isReadable = public(info.isReadable),
    }
    itemDetails(row)
    if public(info.hasNoValue) then row.vendorPrice = 0 end
    row.advice, row.reason = advise(row, log, refs, cursor)
    row.name = row.name or (id and ("Objeto " .. id)) or "Objeto pendiente de identificar"
    return row
end

function inventory:GetItem(bag, slot)
    return readSlot(bag, slot, context())
end

function inventory:ListItems()
    local rows = {}
    local log, refs, cursor = context()
    local slotsAPI = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
    local function addBag(bag)
        for slot = 1, read(slotsAPI, bag) or 0 do
            local row = readSlot(bag, slot, log, refs, cursor)
            if row then rows[#rows + 1] = row end
        end
    end
    local bags = Enum and Enum.BagIndex
    local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_TOTAL_BAG_FRAMES or (bags and bags.ReagentBag) or NUM_BAG_SLOTS or 4
    for bag = 0, lastBag do addBag(bag) end
    local keyring = KEYRING_CONTAINER or (bags and bags.Keyring)
    if keyring and read(C_ActionBar and C_ActionBar.ShouldShowKeyring) then addBag(keyring) end
    return rows
end
