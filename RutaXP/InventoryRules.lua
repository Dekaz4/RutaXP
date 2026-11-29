local _, ns = ...
local inventory = {}
ns.Inventory = inventory

inventory.categoryLabels = {
    quest = "Misión", equipment = "Equipo", material = "Materiales",
    consumable = "Consumibles", recipe = "Recetas", collection = "Colecciones", misc = "Otros", junk = "Grises",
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
local exchangesByItem = {}

local function addReference(byItem, guide, stepIndex, step, goal, rawID)
    local id = tonumber(rawID)
    if not id or id <= 0 then return end
    local quest = goal.directTurninFor or goal.quest or goal.questID or goal.detourQuest
    local resultItem = goal.directTurninFor and goal.resultItem
    if quest and not guide.temporary and not guide.recovery then
        local items = itemsByQuest[quest] or {}
        itemsByQuest[quest] = items
        if resultItem then
            local exchanges = exchangesByItem[id] or {}
            exchangesByItem[id] = exchanges
            exchanges[quest] = resultItem
        else
            items[id] = true
        end
    end
    local refs = byItem[id] or {}
    byItem[id] = refs
    refs[#refs + 1] = {step = stepIndex, quest = quest, title = goal.title or step.title,
        stepOnly = step.only, goalOnly = goal.only, resultItem = resultItem}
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
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    local name = text:match("^(.-)%s*:%s*%d+%s*/%s*%d+%s*$")
        or text:match("^%s*%d+%s*/%s*%d+%s*:?%s+(.+)$")
        or text:match("^(.-)%s*%(%d+%s*/%s*%d+%)%s*$")
        or text
    return name:match("^%s*(.-)%s*$")
end

local function recordObjective(context, title, kind, text, item)
    if type(kind) ~= "string" or kind == "" then return false end
    if kind ~= "item" then return true end
    if (type(item) ~= "number" or item <= 0) and type(text) == "string" then item = tonumber(text:match("|Hitem:(%d+)")) end
    if type(item) == "number" and item > 0 then
        context.byID[item] = title
        return true
    end
    local name = objectiveName(text)
    if not name or name == RETRIEVING_ITEM_INFO or name:match("^[%d%s/%.:]*$") then return false end
    context.byName[name] = title
    return true
end

local function readObjectiveWith(context, title, api, ...)
    if not api then return false end
    local ok, text, kind = pcall(api, ...)
    return ok and recordObjective(context, title, public(kind), public(text))
end

local function readObjectives(context, api, quest, index, title)
    local list = read(api.GetQuestObjectives, quest)
    local count = read(api.GetNumQuestObjectives, quest) or (index and read(GetNumQuestLeaderBoards, index))
    if type(list) ~= "table" then list = nil end
    if type(count) ~= "number" then count = nil end
    if not list and not count then return false end
    local complete = true
    for i = 1, math.max(count or 0, list and #list or 0) do
        local obj = list and public(list[i])
        local found = type(obj) == "table" and recordObjective(context, title, public(obj.type),
            public(obj.text), public(obj.itemID) or public(obj.objectID))
        if not found and not readObjectiveWith(context, title, GetQuestObjectiveInfo, quest, i, false)
            and not (index and readObjectiveWith(context, title, GetQuestLogLeaderBoard, i, index)) then
            complete = false
        end
    end
    return complete
end

local journal, previousQuests = nil, {}

local function recordQuest(context, api, quest, index, title, playerQuest)
    context.seen[quest] = true
    for id in pairs(itemsByQuest[quest] or {}) do context.byID[id] = title end
    local link = index and read(GetQuestLogSpecialItemInfo, index)
    local special = type(link) == "string" and tonumber(link:match("item:(%d+)"))
        or (not index and previousQuests[quest] and previousQuests[quest].special)
    if special then context.byID[special] = title end
    if playerQuest then
        context.visible = context.visible + 1
        context.quests[quest] = {title = title, special = special}
    end
    if not readObjectives(context, api, quest, index, title) and playerQuest then context.readable = false end
end

-- Some clients omit rows below collapsed headers. Confirm each extra ID still belongs
-- to this character. Never change the player's selection or inherit an abandoned quest.
local function recoverCollapsed(context, api, expected)
    if not api.IsOnQuest then return end
    local function recover(quest)
        if context.visible >= expected or type(quest) ~= "number" or quest <= 0 or context.seen[quest] then return end
        context.seen[quest] = true
        if read(api.IsOnQuest, quest) ~= true or read(api.IsQuestTask, quest) or read(api.IsQuestBounty, quest) then return end
        local index = read(api.GetLogIndexForQuestID, quest)
        if type(index) ~= "number" or index < 1 then index = nil end
        local title = read(api.GetTitleForQuestID, quest) or (previousQuests[quest] and previousQuests[quest].title)
        recordQuest(context, api, quest, index, title or ("Misión " .. quest), true)
    end
    for id in pairs(previousQuests) do recover(id) end
    if context.visible >= expected then return end
    for i = 1, read(api.GetNumQuestWatches) or 0 do recover(read(api.GetQuestIDForQuestWatchIndex, i)) end
    if context.visible >= expected then return end
    local map = read(C_Map and C_Map.GetBestMapForUnit, "player")
    local quests = map and read(api.GetQuestsOnMap, map)
    for _, entry in ipairs(quests or {}) do
        if type(public(entry)) == "table" then recover(public(entry.questID)) end
    end
    if context.visible >= expected then return end
    local guide = ns.GetCurrent and ns:GetCurrent()
    for _, step in ipairs(guide and guide.steps or {}) do
        for _, goal in ipairs(step.goals or {step}) do recover(goal.quest or goal.questID or goal.detourQuest) end
        if context.visible >= expected then return end
    end
    for id in pairs(itemsByQuest) do
        if context.visible >= expected then break end
        recover(id)
    end
end

local function readJournal()
    local context = {byID = {}, byName = {}, readable = false, visible = 0, seen = {}, quests = {}}
    local api = C_QuestLog
    if not api or not api.GetNumQuestLogEntries or not api.GetInfo then return context end
    local ok, entries, expected = pcall(api.GetNumQuestLogEntries)
    if not ok or type(public(entries)) ~= "number" then return context end
    context.readable = true
    local missingRow = false
    for i = 1, entries do
        local info = read(api.GetInfo, i)
        if type(info) ~= "table" then
            missingRow = true
        elseif public(info.isHeader) == false then
            local quest = public(info.questID)
            if type(quest) == "number" and quest > 0 then
                local playerQuest = not (public(info.isHidden) or public(info.isInternalOnly) or public(info.isTask) or public(info.isBounty))
                if not context.seen[quest] then recordQuest(context, api, quest, i, public(info.title) or ("Misión " .. quest), playerQuest) end
            else
                missingRow = true
            end
        elseif public(info.isHeader) ~= true then
            missingRow = true
        end
    end
    if type(public(expected)) == "number" then
        if context.visible < expected then recoverCollapsed(context, api, expected) end
        if context.visible < expected then context.readable = false end
    elseif missingRow then context.readable = false end
    if context.readable then
        previousQuests = context.quests
    else
        for quest, info in pairs(context.quests) do previousQuests[quest] = info end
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
    pcall(events.RegisterEvent, events, "QUEST_DATA_LOAD_RESULT")
    events:SetScript("OnEvent", function() journal = nil end)
end

local function needsExchange(quest, result)
    local count = read(C_Item and C_Item.GetItemCount, result, false) or read(GetItemCount, result, false)
    return (not count or count == 0) and read(C_QuestLog and C_QuestLog.IsComplete, quest) ~= true
end

local function activeExchangeNeed(log, id)
    local exchanges = exchangesByItem[id]
    if not exchanges then return end
    for quest, result in pairs(exchanges) do
        if log.quests[quest] and needsExchange(quest, result) then return log.quests[quest].title end
    end
end

local function guideNeed(refs, id, cursor)
    for _, ref in ipairs(refs and refs[id] or {}) do
        if ref.step >= cursor and (not ref.quest or not ns.IsQuestDelivered or not ns:IsQuestDelivered(ref.quest))
            and (not ref.resultItem or needsExchange(ref.quest, ref.resultItem))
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
    local ok, name, link, quality, level, minLevel, _, _, _, equipLoc, icon, price, class, subclass, bind, _, _, reagent = pcall(fn, row.link or row.itemID)
    if not ok or not public(name) then return end
    row.name, row.link = name, row.link or public(link)
    row.quality, row.icon = public(quality) or row.quality, row.icon or public(icon)
    row.vendorPrice = public(price)
    row.equipLoc, row.itemLevel, row.minLevel = public(equipLoc), public(level), public(minLevel)
    row.classID, row.subclassID, row.bindType = public(class), public(subclass), public(bind)
    row.reagent = public(reagent)
end

local categories = {
    [0] = "consumable", [1] = "equipment", [2] = "equipment", [3] = "material", [4] = "equipment",
    [5] = "material", [6] = "consumable", [7] = "material", [8] = "material", [11] = "equipment",
    [9] = "recipe", [12] = "quest", [13] = "quest", [19] = "equipment",
}

local function saleAdvice(row, reason, junk)
    local quote
    if row.bound == false and ns.GetInventoryDisplayQuote then
        quote = ns:GetInventoryDisplayQuote(row.link or row.itemID, row.bag, row.slot)
        row.quote = quote
    end
    if quote and not quote.baseReference and (quote.unitPrice or 0) > row.vendorPrice then
        return "sell", reason .. " Puedes venderlo en subasta."
    end
    if row.vendorPrice > 0 then return "sell", reason .. " El mercader lo compra." end
    if junk then
        local age = quote and quote.seenAt and time and time() - quote.seenAt
        local checkedEmpty = age and age >= 0 and age < 1800 and not quote.reference and quote.hasListings == false
        if row.bound == true or checkedEmpty then
            return "discard", "Gris sin uso conocido ni valor de venta."
        end
    end
    return "review", "El mercader no paga por él y falta un precio de subasta confirmado."
end

local function advise(row, log, refs, cursor)
    local needed = log.byID[row.itemID] or log.byName[row.name] or activeExchangeNeed(log, row.itemID)
    local quest = needed or row.questItem or row.classID == 12 or row.bindType == 4
    local future = guideNeed(refs, row.itemID, cursor)
    local greyJunk = row.quality == 0 and row.classID == 15 and row.subclassID == 0
    local collectible = row.classID == 17 or (row.classID == 15 and (row.subclassID == 2 or row.subclassID == 5))
    row.category = (quest or future) and "quest" or collectible and "collection" or row.reagent and "material" or categories[row.classID]
        or (greyJunk and "junk" or "misc")
    if row.isProtected then return "keep", "Lo has protegido para este personaje." end
    if needed then return "keep", "Tu diario lo necesita para «" .. needed .. "»." end
    if quest then return "keep", "El juego lo marca como objeto de misión o de inicio de misión." end
    if future then return "keep", "Lo usarás en la guía activa para «" .. future .. "»." end
    if row.itemID == 6948 then return "keep", "Piedra de hogar para volver a tu posada." end
    if row.classID == 13 then return "keep", "Es una llave." end
    if collectible then return "keep", "Es una mascota o montura de colección." end
    if row.hasLoot or row.isReadable then return "review", "Ábrelo o lee su contenido antes de decidir." end
    if not row.name or not row.classID or type(row.vendorPrice) ~= "number" or row.quality == nil then
        return "review", "Faltan datos del objeto."
    end
    if not log.readable then return "review", "Esperando a que carguen los objetivos de tu diario." end
    if row.questItem ~= false or row.isLocked ~= false or row.hasLoot ~= false or row.isReadable ~= false then
        return "review", "Espera a que la mochila confirme el estado del objeto."
    end
    local advice, reason = ns.InventorySuppliesAdvice(row)
    if not advice and categories[row.classID] == "equipment" then
        advice, reason = ns.InventoryEquipmentAdvice(row)
    end
    if advice == "sell" then return saleAdvice(row, reason) end
    if advice then return advice, reason end
    if greyJunk and row.category == "junk" then
        if read(C_Item and C_Item.GetItemSpell or GetItemSpell, row.link or row.itemID) then
            return "keep", "Este objeto tiene un efecto al usarlo."
        end
        return saleAdvice(row, "Es un objeto gris de desecho.", true)
    end
    if row.category == "material" then return "review", "Puede servir para una receta." end
    if row.category == "equipment" then return "review", "Puede servirte como equipo alternativo." end
    if row.category == "recipe" then return "review", "Comprueba si puedes aprender esta receta." end
    if row.category == "consumable" then return "review", "Puede usarse mientras juegas." end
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
