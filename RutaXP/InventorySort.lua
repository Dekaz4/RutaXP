local _, ns = ...
local sorter = {}
ns.InventorySort = sorter

local active, status
local groups = {advice=true, category=true, custom=true, bag=true, none=true}
local orders = {name=true, count=true, market=true, vendor=true}
local reserved = {"DisableAutoSort", "ClassEquipment", "ClassConsumables", "ClassProfessionGoods",
    "ClassJunk", "ClassQuestItems", "ClassReagents", "ExcludeJunkSell", "ExpansionCurrent", "ExpansionLegacy"}
local changed = "La mochila ha cambiado. Vuelve a pulsar «Ordenar mis bolsas»."
local waiting = "Esperando a que WoW desbloquee las casillas."

local function update(message)
    status = message
    if ns.OnInventorySortChanged then ns:OnInventorySortChanged() end
end

local function finish(message)
    active = nil
    update(message)
end

function sorter:IsRunning() return active ~= nil end
function sorter:GetStatus() return status end
function sorter:Stop()
    if active then finish("Organización detenida.") end
end

local function plain(value)
    return not issecretvalue or not issecretvalue(value)
end

local function available(bag)
    if bag == 0 then
        return C_Container.GetBackpackAutosortDisabled() == false
            and not (C_Container.GetBackpackSellJunkDisabled and C_Container.GetBackpackSellJunkDisabled())
    end
    local _, family = C_Container.GetContainerNumFreeSlots(bag)
    if not plain(family) or family ~= 0 then return false end
    for _, key in ipairs(reserved) do
        local flag = Enum.BagSlotFlags[key]
        if flag and C_Container.GetBagSlotFlag(bag, flag) ~= false then return false end
    end
    return true
end

-- false is a confirmed empty cell. Missing or protected item fields are never empties.
local function contents(cell)
    local info = C_Container.GetContainerItemInfo(cell.bag, cell.slot)
    if not plain(info) then return nil, changed end
    if info == nil then return false end
    if type(info) ~= "table" or not plain(info.isLocked) or info.isLocked ~= false then return nil, waiting end
    if not plain(info.itemID) or type(info.itemID) ~= "number" or not plain(info.hyperlink)
        or type(info.hyperlink) ~= "string" or not plain(info.stackCount) or type(info.stackCount) ~= "number"
        or not plain(info.isBound) or type(info.isBound) ~= "boolean" then
        return nil, "Esperando los datos del objeto."
    end
    return {id=info.itemID, link=info.hyperlink, count=info.stackCount, bound=info.isBound}
end

local function same(a, b)
    if not a or not b then return a == b end
    return a.id == b.id and a.link == b.link and a.count == b.count and a.bound == b.bound
end

local function readPlan(run)
    local cells, desired = {}, {}
    local separate = run.group == "bag"
    for bag=0, NUM_BAG_SLOTS or 4 do
        local slots = C_Container.GetContainerNumSlots(bag)
        if slots > 0 and available(bag) then
            local section = separate and bag or 0
            desired[section] = desired[section] or {}
            for slot=1, slots do
                local cell = {bag=bag, slot=slot, section=section}
                local item, why = contents(cell)
                if item == nil then return nil, why end
                cells[#cells+1] = cell
                cell.item = item
                if item then
                    local row = ns.Inventory:GetItem(bag, slot)
                    if not row or row.itemID ~= item.id or row.link ~= item.link or row.count ~= item.count
                        or not row.classID or not row.name then return nil, "Esperando los datos del objeto." end
                    if run.order == "market" and not item.bound and not row.quote then
                        row.quote = ns:GetInventoryDisplayQuote(row.link, bag, slot)
                    end
                    item.cell, item.initial, item.row = cell, #cells, row
                    table.insert(desired[section], item)
                end
            end
        end
    end
    for _, items in pairs(desired) do
        table.sort(items, function(a,b)
            if ns.InventoryUI:CompareItems(a.row,b.row,run.group,run.order) then return true end
            if ns.InventoryUI:CompareItems(b.row,a.row,run.group,run.order) then return false end
            return a.initial < b.initial
        end)
    end
    local index = {}
    for _, cell in ipairs(cells) do
        local n = (index[cell.section] or 0) + 1
        cell.want = desired[cell.section][n]
        index[cell.section] = n
    end
    run.cells, run.index = cells, 1
    return true
end

local function exchange(a,b)
    a.item,b.item = b.item,a.item
    if a.item then a.item.cell = a end
    if b.item then b.item.cell = b end
end

local function nextMove(run)
    if run.second then
        local move = run.second
        run.second, run.third = run.third, nil
        return move
    end
    while run.index <= #run.cells do
        local to = run.cells[run.index]
        local want = to.want
        if want and want ~= to.item then
            local from = want.cell
            if same(want,to.item) then
                -- Equivalent stacks already occupy the desired positions.
                exchange(from,to)
            elseif not to.item or want.id ~= to.item.id then
                return {from=from,to=to}
            else
                -- Swapping same-ID stacks directly can merge them or change binding.
                -- Rotate through a free cell or a different item in the same sorting section.
                local third
                for _, cell in ipairs(run.cells) do
                    if cell.section == to.section then
                        if not cell.item then third=cell; break end
                        if not third and cell.item.id ~= want.id then third=cell end
                    end
                end
                if third then
                    run.second, run.third = {from=from,to=to}, {from=third,to=from}
                    return {from=to,to=third}
                end
                if want.link == to.item.link and want.bound == to.item.bound and want.count > to.item.count then
                    return {from=from,to=to,merge=true}
                end
                return nil, "Hace falta una casilla libre para intercambiar estas dos pilas."
            end
        end
        run.index = run.index + 1
    end
end

local function cursor()
    local kind, id = GetCursorInfo()
    if not plain(kind) or not plain(id) then return "unknown" end
    return kind, id
end

local function busyCursor()
    return cursor() or (SpellIsTargeting and SpellIsTargeting())
end

local function startMove(move)
    local a,b = move.from, move.to
    if not available(a.bag) or not available(b.bag) or a.slot > C_Container.GetContainerNumSlots(a.bag)
        or b.slot > C_Container.GetContainerNumSlots(b.bag) then return nil, changed end
    local left, why = contents(a)
    if left == nil then return nil, why end
    local right, whyRight = contents(b)
    if right == nil then return nil, whyRight end
    if not same(a.item,left) or not same(b.item,right) then return nil, changed end
    local pick = C_Container.PickupContainerItem
    local ok = pcall(pick, a.bag, a.slot)
    local kind, id = cursor()
    if ok and kind == "item" and id == a.item.id then
        ok = pcall(pick, b.bag, b.slot)
        kind, id = cursor()
        if ok and not kind then return true end
    end
    -- This pair is synchronous; only cancel the specific pickup made by this call.
    if kind == "item" and id == a.item.id then pcall(ClearCursor) end
    return nil, "WoW no ha permitido mover el objeto. Vuelve a pulsar «Ordenar mis bolsas»."
end

local function settled(run, move)
    local a, b = move.from, move.to
    local left = contents(a)
    local right = contents(b)
    if left == nil or right == nil then return false end
    if same(left,b.item) and same(right,a.item) then
        exchange(a,b)
        return true
    end
    if move.merge and right and right.id == a.item.id and right.link == a.item.link and right.bound == a.item.bound
        and right.count > b.item.count and (not left or (left.link == a.item.link and left.bound == a.item.bound))
        and (left and left.count or 0) + right.count == a.item.count + b.item.count then
        run.cells = nil -- Fewer stacks, or a now-full destination; replan with the actual quantities.
        return true
    end
    return false
end

local function advance(run)
    if active ~= run then return end
    if InCombatLockdown() then finish("Organización detenida por combate."); return end
    if busyCursor() then finish("Deja libre el cursor para ordenar las bolsas."); return end
    if GetTime() >= run.deadline then
        finish(run.pending and "WoW no confirmó el movimiento. Vuelve a pulsar «Ordenar mis bolsas»."
            or "WoW aún no ha cargado o desbloqueado las casillas.")
        return
    end
    if run.pending then
        if not settled(run,run.pending) then return end
        run.pending = nil
        run.moves = run.moves + 1
        run.deadline = GetTime() + 6
    end
    if not run.cells then
        local ok, why = readPlan(run)
        if not ok then
            if status ~= why then update(why) end
            return
        end
        if #run.cells == 0 then finish("No hay bolsas normales disponibles para organizar."); return end
        update("Organizando las bolsas…")
    end
    local move, why = run.retry
    if not move then move, why = nextMove(run) end
    if not move then
        if not why then
            for _, cell in ipairs(run.cells) do
                if not same(contents(cell),cell.item) then why = changed; break end
            end
        end
        finish(why or (run.moves > 0 and "Bolsas organizadas." or "Las bolsas ya estaban en orden."))
        return
    end
    local ok, problem = startMove(move)
    if ok then
        run.retry, run.pending = nil, move
    elseif problem == waiting then
        run.retry = move
    else
        finish(problem)
    end
end

local function tick(run)
    if active ~= run then return end
    local ok = pcall(advance, run)
    if not ok then finish("No se pudo leer la mochila. Vuelve a pulsar «Ordenar mis bolsas».") end
    if active == run then C_Timer.After(.12, function() tick(run) end) end
end

function sorter:Start(group, order)
    if active then return false, status end
    if not groups[group] or not orders[order] then return false, "Selecciona cómo quieres organizar las bolsas." end
    if not (C_Container and C_Container.PickupContainerItem and C_Container.GetContainerItemInfo
        and C_Container.GetContainerNumSlots and C_Container.GetContainerNumFreeSlots and C_Container.GetBagSlotFlag
        and C_Container.GetBackpackAutosortDisabled and Enum and Enum.BagSlotFlags and Enum.BagSlotFlags.DisableAutoSort
        and C_Timer and C_Timer.After and GetTime and InCombatLockdown and GetCursorInfo and ClearCursor) then
        return false, "Este cliente no permite organizar las bolsas con RutaXP."
    end
    if InCombatLockdown() then return false, "Espera a salir de combate." end
    if busyCursor() then return false, "Deja libre el cursor para ordenar las bolsas." end
    local run = {group=group, order=order, moves=0, deadline=GetTime()+6}
    active = run
    tick(run)
    return true, status
end
