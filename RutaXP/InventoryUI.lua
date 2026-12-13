local _, ns = ...
local ui = {page=1, rows={}}
ns.InventoryUI = ui

local pageSize = 8
local template = BackdropTemplateMixin and "BackdropTemplate" or nil
local groups = {{"advice", "Tener / Vender / Tirar"}, {"category", "Tipo de objeto"}, {"bag", "Bolsa"}, {"none", "Sin agrupar"}, {"custom", "Mis grupos"}}
local sorts = {{"name", "Nombre"}, {"count", "Cantidad"}, {"market", "Precio de subasta"}, {"vendor", "Precio de mercader"}}
local filters = {{"all", "Todo"}, {"protected", "Mis protegidos"}, {"keep", "Tener"},
    {"sell", "Vender"}, {"discard", "Tirar"}}
local adviceColors = {keep={.57, .9, .67}, review={1, .82, .42}, sell={.56, .84, 1}, discard={.8, .77, .72}}

local function settings()
    if type(ns.char.inventory) ~= "table" then ns.char.inventory = {} end
    return ns.char.inventory
end

local function choice(key, values)
    local stored = settings()[key]
    if key == "filter" and stored == "review" then stored = "keep" end
    for _, option in ipairs(values) do
        if option[1] == stored then return option[1], option[2] end
    end
    return values[1][1], values[1][2]
end

local function bagName(bag)
    if bag == 0 then return "Mochila" end
    if bag == -2 or bag == KEYRING_CONTAINER then return "Llavero" end
    if Enum and Enum.BagIndex and bag == Enum.BagIndex.ReagentBag then return "Bolsa de reactivos" end
    return "Bolsa " .. tostring(bag)
end

local function coin(value)
    if type(value) ~= "number" then return "—" end
    if GetCoinTextureString and value > 0 then return GetCoinTextureString(value) end
    return tostring(math.floor(value)) .. " c"
end

local function skin(frame, gold)
    if frame.SetBackdrop and ns.JourneyCardBackdrop then
        frame:SetBackdrop(ns.JourneyCardBackdrop)
        ns.StyleJourneyCard(frame, gold)
    end
end

local function label(parent, font, width)
    local text = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    text:SetJustifyH("LEFT")
    text:SetWordWrap(false)
    if width then text:SetWidth(width) end
    return text
end

local function button(parent, width, caption, callback)
    local b = CreateFrame("Button", nil, parent, template)
    skin(b, true)
    b:SetSize(width, 24)
    local text = label(b, "GameFontNormalSmall")
    text:SetPoint("CENTER")
    b:SetFontString(text)
    b:SetNormalFontObject("GameFontNormalSmall")
    b:SetDisabledFontObject("GameFontDisableSmall")
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b:SetText(caption)
    b:SetScript("OnClick", callback)
    return b
end

local function adviceLabel(item)
    return ns.Inventory.adviceLabels[item.advice] or "Tener"
end

local function groupLabel(item, by)
    local inventory = ns.Inventory
    if by == "category" then return inventory.categoryLabels[item.category] or "Otros" end
    if by == "advice" then return adviceLabel(item) end
    if by == "bag" then return bagName(item.bag) end
    if by == "custom" then
        local saved = settings().customGroups
        local name = type(saved) == "table" and saved[item.itemID]
        return type(name) == "string" and name ~= "" and name or "Sin grupo"
    end
    return ""
end

local adviceOrder = {keep=1, review=1, sell=2, discard=3}

-- Return nil on a tie so the panel and the physical sorter can each preserve
-- the slot order of otherwise identical stacks.
function ui:CompareItems(a, b, by, order)
    if by == "advice" then
        local av, bv = adviceOrder[a.advice] or 1, adviceOrder[b.advice] or 1
        if av ~= bv then return av < bv end
    elseif by == "bag" then
        if a.bag ~= b.bag then return a.bag < b.bag end
    elseif by == "category" or by == "custom" then
        local ag, bg = groupLabel(a, by), groupLabel(b, by)
        if ag ~= bg then return ag < bg end
    end
    local av, bv
    if order == "market" then av, bv = a.quote and a.quote.unitPrice, b.quote and b.quote.unitPrice
    elseif order == "vendor" then av, bv = a.vendorPrice, b.vendorPrice
    elseif order == "count" then av, bv = a.count, b.count end
    if (av or -1) ~= (bv or -1) then return (av or -1) > (bv or -1) end
    if a.name ~= b.name then return a.name < b.name end
    if (a.itemID or 0) ~= (b.itemID or 0) then return (a.itemID or 0) < (b.itemID or 0) end
end

local function matched(item, filter, query)
    if filter == "protected" and not item.isProtected then return false end
    if filter ~= "all" and filter ~= "protected" and ns.Inventory.adviceLabels[filter] ~= adviceLabel(item) then return false end
    return query == "" or item.name:lower():find(query, 1, true) ~= nil
end

local function selected(item)
    return item and ui.selection and ui.selection.bag == item.bag and ui.selection.slot == item.slot
        and ui.selection.itemID == item.itemID and ui.selection.link == item.link
end

local function showDetails(item, marketState)
    local d = ui.detail
    ui.current = item
    local id = item and item.itemID
    if d.groupItemID ~= id then
        d.groupItemID = id
        local saved = settings().customGroups
        local stored = id and type(saved) == "table" and saved[id]
        d.groupName:SetText(type(stored) == "string" and stored or "")
        d.groupName:ClearFocus()
    end
    d.groupEdit:SetShown(type(id) == "number" and id > 0)
    if not item then
        d.title:SetText("Selecciona un objeto para ver el motivo del consejo")
        d.reason:SetText("")
        d.market:SetText("")
        d.vendor:SetText("")
        d.protect:SetEnabled(false)
        d.protect:SetText("Proteger objeto")
        d.lookup:SetEnabled(false)
        return
    end
    local ref = item.link or item.itemID
    d.title:SetText((item.name or "Objeto") .. "  ·  " .. bagName(item.bag) .. ", casilla " .. item.slot)
    d.reason:SetText(item.reason and (adviceLabel(item) .. "  ·  " .. item.reason) or adviceLabel(item))
    local market = item.bound and "Objeto ligado" or ns:GetInventoryMarketText(ref, item.bag, item.slot)
    if not item.bound then
        local hints = {unavailable="Consulta directa no disponible.",
            ["unknown-house"]="Vuelve a hablar con el subastador."}
        if hints[marketState] then market = (market or "Sin cotización") .. "  ·  " .. hints[marketState] end
    end
    d.market:SetText(market or "Sin cotización")
    d.vendor:SetText("Mercader por unidad  " .. coin(item.vendorPrice))
    d.protect:SetText(item.isProtected and "Quitar protección" or "Proteger objeto")
    d.protect:SetEnabled(type(item.itemID) == "number" and item.itemID > 0)
    local scanning = ns.InventoryScan and ns.InventoryScan:Progress() ~= nil
    d.lookup:SetEnabled(not item.bound and ref ~= nil and (marketState == "ready" or marketState == "throttled") and not scanning)
end

local function updateSortState()
    local sorting = ns.InventorySort:IsRunning()
    local scanning = ns.InventoryScan and ns.InventoryScan:Progress() ~= nil
    local combat = InCombatLockdown and InCombatLockdown()
    ui.sortBags:SetText(sorting and "Detener ordenación" or "Ordenar mis bolsas")
    ui.sortBags:SetEnabled(sorting or not (combat or scanning))
    ui.group:SetEnabled(not sorting)
    ui.sort:SetEnabled(not sorting)
    local message = ui.sortMessage
    if sorting then message = ns.InventorySort:GetStatus()
    elseif combat then message = "Podrás ordenar las bolsas cuando salgas de combate."
    elseif scanning then message = "Espera a que termine la consulta de precios para ordenar."
    elseif choice("filter", filters) ~= "all" or ui.search:GetText() ~= "" then
        message = message or "Al ordenar se incluyen también los objetos que oculta la lista."
    elseif not message and choice("groupBy", groups) == "advice" then
        message = "Tener primero, después Vender y al final Tirar."
    end
    ui.sortStatus:SetText(message or "")
end

local function refresh()
    if not ui.frame or not ui.frame:IsShown() then return end
    if not ui.items then
        ui.items = ns.Inventory:ListItems()
        for _, item in ipairs(ui.items) do
            item.quote = item.quote or (not item.bound and ns:GetInventoryDisplayQuote(item.link or item.itemID, item.bag, item.slot)) or nil
        end
    end
    local by, groupText = choice("groupBy", groups)
    local order, sortText = choice("sortBy", sorts)
    local filter, filterText = choice("filter", filters)
    ui.group:SetText(groupText)
    ui.sort:SetText(sortText)
    ui.filter:SetText(filterText)
    ui.tips:SetChecked(settings().showBagTooltip ~= false)
    local marketState = ns:GetInventoryMarketScanState()
    updateSortState()
    if ui.scan then
        local done, total = ns.InventoryScan:Progress()
        ui.scan:SetText(done and ("Cancelar " .. done .. "/" .. total) or "Actualizar precios")
        ui.scan:SetEnabled(not ns.InventorySort:IsRunning() and (done ~= nil or marketState == "ready" or marketState == "throttled"))
    end
    local query = (ui.search:GetText() or ""):lower()
    local visible = {}
    for _, item in ipairs(ui.items) do
        if matched(item, filter, query) then
            item.group = groupLabel(item, by)
            visible[#visible+1] = item
        end
    end
    table.sort(visible, function(a, b)
        local less = ui:CompareItems(a, b, by, order)
        if less ~= nil then return less end
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end)
    ui.pages = math.max(1, math.ceil(#visible/pageSize))
    ui.page = math.min(ui.page, ui.pages)
    local first = (ui.page-1)*pageSize
    local lastGroup, current
    for i, row in ipairs(ui.rows) do
        local item = visible[first+i]
        row.item = item
        if item then
            if item.group ~= "" and lastGroup ~= item.group then
                row.group:SetText(item.group)
            else
                row.group:SetText("")
            end
            lastGroup = item.group
            row.icon:SetTexture(item.icon or 134400)
            row.name:SetText((item.isProtected and "|TInterface\\Buttons\\LockButton-Locked-Up:12|t " or "") .. item.name)
            local colors = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[item.quality]
            row.name:SetTextColor(colors and colors.r or 1, colors and colors.g or 1, colors and colors.b or 1)
            row.count:SetText(item.count or 1)
            row.advice:SetText(adviceLabel(item) .. (item.advice == "review" and " ?" or ""))
            row.advice:SetTextColor(unpack(adviceColors[item.advice] or adviceColors.keep))
            local price = item.quote and item.quote.unitPrice and ns:GetInventoryCompactPrice(item)
            row.price:SetText(price or "")
            local isSelected = selected(item) == true
            row.mark:SetShown(isSelected)
            if isSelected then current = item end
            row:Show()
        else
            row:Hide()
        end
    end
    ui.empty:SetText(#ui.items == 0 and "Tus bolsas están vacías." or "Ningún objeto coincide con este filtro.")
    ui.empty:SetShown(#visible == 0)
    ui.counter:SetText(#visible .. " casillas  ·  " .. ui.page .. " / " .. ui.pages)
    ui.prev:SetEnabled(ui.page > 1)
    ui.next:SetEnabled(ui.page < ui.pages)
    if not current then ui.selection = nil end
    showDetails(current, marketState)
end

local function changePage(delta)
    ui.page = math.max(1, math.min(ui.pages or 1, ui.page+delta))
    refresh()
end

local function showOptions(anchor, key, values)
    local menu = ui.menu
    if menu:IsShown() and menu.anchor == anchor then menu:Hide(); return end
    menu.anchor = anchor
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, 0)
    menu:SetSize(anchor:GetWidth()+12, #values*24+8)
    for i, option in ipairs(values) do
        local b = menu.rows[i]
        if not b then
            b = button(menu, 1, "", function(self)
                settings()[menu.key] = self.value
                ui.sortMessage = nil
                menu:Hide()
                ui.page = 1
                refresh()
            end)
            menu.rows[i] = b
            b:SetPoint("TOPLEFT", 4, -4-(i-1)*24)
            b:SetPoint("TOPRIGHT", -4, -4-(i-1)*24)
        end
        b.value = option[1]
        b:SetText((choice(key, values) == option[1] and "✓ " or "") .. option[2])
        b:Show()
    end
    for i=#values+1,#menu.rows do menu.rows[i]:Hide() end
    menu.key = key
    menu:Show()
end

local function buildRow(frame, i)
    local row = CreateFrame("Button", nil, frame)
    row:SetPoint("TOPLEFT", 15, -123-(i-1)*28)
    row:SetSize(600, 28)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.mark = row:CreateTexture(nil, "BACKGROUND")
    row.mark:SetAllPoints()
    row.mark:SetColorTexture(.42, .33, .12, .52)
    row.group = label(row, "GameFontNormalSmall", 107)
    row.group:SetPoint("LEFT", 0, 0)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetPoint("LEFT", 109, 0)
    row.icon:SetSize(21, 21)
    row.name = label(row, "GameFontHighlightSmall", 195)
    row.name:SetPoint("LEFT", 134, 0)
    row.count = label(row, "GameFontHighlightSmall", 37)
    row.count:SetPoint("LEFT", 330, 0)
    row.advice = label(row, "GameFontHighlightSmall", 105)
    row.advice:SetPoint("LEFT", 370, 0)
    row.price = label(row, "GameFontHighlightSmall", 123)
    row.price:SetPoint("LEFT", 477, 0)
    row:SetScript("OnClick", function(self)
        ui.selection = self.item
        refresh()
    end)
    row:SetScript("OnEnter", function(self)
        local item = self.item
        if item and item.link and GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink(item.link)
            ns:AddInventoryCompactLine(GameTooltip, item)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

local function selector(frame, caption, x, width, key, values)
    local heading = label(frame, "GameFontNormalSmall")
    heading:SetText(caption)
    heading:SetPoint("TOPLEFT", x, -43)
    local b = button(frame, width, "", function(anchor) showOptions(anchor, key, values) end)
    b:SetPoint("TOPLEFT", x, -60)
    local arrow = b:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")
    arrow:SetSize(13, 13)
    arrow:SetPoint("RIGHT", -3, 0)
    return b
end

local function createPanel()
    local f = CreateFrame("Frame", "RutaXPInventoryFrame", UIParent, template)
    ui.frame = f
    f:Hide()
    f:SetSize(630, 565)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    skin(f, true)
    if UISpecialFrames then table.insert(UISpecialFrames, "RutaXPInventoryFrame") end
    local emblem = f:CreateTexture(nil, "ARTWORK")
    if ns.SetJourneyEmblem then ns.SetJourneyEmblem(emblem) end
    emblem:SetSize(34, 34)
    emblem:SetPoint("TOPLEFT", 9, -4)
    local title = label(f, "GameFontNormalLarge")
    title:SetText("Bolsas de RutaXP")
    title:SetPoint("TOPLEFT", 49, -13)
    local marketCredit = label(f, "GameFontHighlightSmall")
    marketCredit:SetPoint("TOPRIGHT", -38, -16)
    marketCredit:SetText("Data by Umbral Market · https://umbralmarket.com/forever")
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -3, -3)
    close:SetScript("OnClick", function() f:Hide() end)
    local searchLabel = label(f, "GameFontNormalSmall")
    searchLabel:SetText("Buscar en la lista")
    searchLabel:SetPoint("TOPLEFT", 15, -43)
    local search = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    ui.search = search
    search:SetPoint("TOPLEFT", 19, -60)
    search:SetSize(143, 24)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    search:SetScript("OnTextChanged", function() ui.page = 1; ui.sortMessage = nil; refresh() end)
    ui.group = selector(f, "Agrupar por", 169, 149, "groupBy", groups)
    ui.sort = selector(f, "Dentro de cada grupo", 324, 149, "sortBy", sorts)
    ui.filter = selector(f, "Mostrar en la lista", 483, 130, "filter", filters)
    local columns = {{"Grupo", 15}, {"Objeto", 124}, {"Cant.", 345}, {"Consejo", 385}, {"Subasta / ud.", 492}}
    for _, column in ipairs(columns) do
        local name = label(f, "GameFontNormalSmall")
        name:SetPoint("TOPLEFT", column[2], -103)
        name:SetText(column[1])
    end
    for i=1,pageSize do ui.rows[i] = buildRow(f, i) end
    ui.empty = label(f, "GameFontHighlight")
    ui.empty:SetPoint("TOP", 0, -202)
    ui.prev = button(f, 29, "<", function() changePage(-1) end)
    ui.prev:SetPoint("TOPRIGHT", -47, -352)
    ui.next = button(f, 29, ">", function() changePage(1) end)
    ui.next:SetPoint("LEFT", ui.prev, "RIGHT", 2, 0)
    ui.counter = label(f, "GameFontHighlightSmall")
    ui.counter:SetPoint("RIGHT", ui.prev, "LEFT", -7, 0)
    ui.tips = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    ui.tips:SetSize(22, 22)
    ui.tips:SetPoint("TOPLEFT", 13, -354)
    local tipLabel = label(ui.tips, "GameFontHighlightSmall")
    tipLabel:SetPoint("LEFT", ui.tips, "RIGHT", 1, 0)
    tipLabel:SetText("Consejo en las bolsas")
    ui.tips:SetHitRectInsets(0, -124, 0, 0)
    ui.tips:SetScript("OnClick", function(b) settings().showBagTooltip = not not b:GetChecked() end)
    ui.sortBags = button(f, 134, "Ordenar mis bolsas", function()
        if ns.InventorySort:IsRunning() then ns.InventorySort:Stop(); return end
        if InCombatLockdown and InCombatLockdown() then updateSortState(); return end
        if GetCursorInfo and GetCursorInfo() then
            ui.sortMessage = "Deja lo que llevas en el cursor antes de ordenar."
            updateSortState()
            return
        end
        if ns.InventoryScan and ns.InventoryScan:Progress() ~= nil then return end
        local by = choice("groupBy", groups)
        local order = choice("sortBy", sorts)
        local ok, message = ns.InventorySort:Start(by, order)
        if ok then ui.selection, ui.items = nil, nil end
        ui.sortMessage = message or ns.InventorySort:GetStatus()
        refresh()
    end)
    ui.sortBags:SetPoint("TOPLEFT", 166, -352)
    ui.sortBags:SetScript("OnEnter", function(b)
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText("Ordenar mis bolsas")
        GameTooltip:AddLine("Aplica el grupo y el orden elegidos a toda la mochila y a tus bolsas normales. Las bolsas especiales y las que has filtrado o excluido en WoW conservan sus casillas.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    ui.sortBags:SetScript("OnLeave", GameTooltip_Hide)
    if ns.InventoryScan then
        ui.scan = button(f, 123, "Actualizar precios", function()
            if ns.InventoryScan:Progress() ~= nil then
                ns.InventoryScan:Stop()
            else
                local ok, message = ns.InventoryScan:Start()
                if not ok and message then ns:Print(message) end
            end
            refresh()
        end)
        ui.scan:SetPoint("TOPLEFT", 307, -352)
        ui.scan:SetScript("OnEnter", function(b)
            GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
            GameTooltip:SetText("Actualizar precios")
            GameTooltip:AddLine("Habla con un subastador para consultar los precios de tus objetos.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        if ui.scan.SetMotionScriptsWhileDisabled then ui.scan:SetMotionScriptsWhileDisabled(true) end
        ui.scan:SetScript("OnLeave", GameTooltip_Hide)
    end
    ui.sortStatus = label(f, "GameFontHighlightSmall", 600)
    ui.sortStatus:SetPoint("TOPLEFT", 16, -381)
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseWheel", function(_, delta) changePage(delta > 0 and -1 or 1) end)
    local d = CreateFrame("Frame", nil, f, template)
    skin(d)
    ui.detail = d
    d:SetPoint("TOPLEFT", 10, -405)
    d:SetPoint("BOTTOMRIGHT", -10, 10)
    d.title = label(d, "GameFontNormal", 590)
    d.title:SetPoint("TOPLEFT", 9, -8)
    d.reason = label(d, "GameFontHighlightSmall", 590)
    d.reason:SetWordWrap(true)
    d.reason:SetPoint("TOPLEFT", 9, -27)
    d.market = label(d, "GameFontHighlightSmall", 590)
    d.market:SetPoint("TOPLEFT", 9, -60)
    d.groupEdit = CreateFrame("Frame", nil, d)
    d.groupEdit:SetPoint("TOPLEFT", 9, -80)
    d.groupEdit:SetSize(370, 24)
    local groupLabelText = label(d.groupEdit, "GameFontNormalSmall")
    groupLabelText:SetPoint("LEFT")
    groupLabelText:SetText("Mi grupo")
    d.groupName = CreateFrame("EditBox", nil, d.groupEdit, "InputBoxTemplate")
    d.groupName:SetSize(160, 22)
    d.groupName:SetAutoFocus(false)
    d.groupName:SetMaxLetters(30)
    d.groupName:SetPoint("LEFT", groupLabelText, "RIGHT", 12, 0)
    d.groupName:SetScript("OnEscapePressed", d.groupName.ClearFocus)
    local function saveGroup()
        local id = d.groupItemID
        if not ui.items then refresh() end
        if not id or not ui.current or ui.current.itemID ~= id then return end
        local name = (d.groupName:GetText() or ""):gsub("|", ""):match("^%s*(.-)%s*$")
        local prefs = settings()
        if type(prefs.customGroups) ~= "table" then prefs.customGroups = {} end
        prefs.customGroups[id] = name ~= "" and name or nil
        if name ~= "" then prefs.groupBy = "custom" end
        d.groupName:SetText(name)
        d.groupName:ClearFocus()
        refresh()
    end
    d.groupName:SetScript("OnEnterPressed", saveGroup)
    d.saveGroup = button(d.groupEdit, 98, "Guardar grupo", saveGroup)
    d.saveGroup:SetPoint("LEFT", d.groupName, "RIGHT", 5, 0)
    d.vendor = label(d, "GameFontHighlightSmall")
    d.vendor:SetPoint("BOTTOMLEFT", 9, 16)
    d.lookup = button(d, 132, "Consultar subasta", function()
        if not ui.items then refresh() end
        local item = ui.current
        if item and not item.bound then
            local _, message = ns:RequestInventoryMarketQuote(item.link or item.itemID, item.bag, item.slot)
            if message then d.market:SetText(message) end
        end
    end)
    d.lookup:SetPoint("BOTTOMRIGHT", -8, 8)
    d.protect = button(d, 139, "Proteger objeto", function()
        if not ui.items then refresh() end
        local item = ui.current
        if item and item.itemID then
            ns.Inventory:SetProtected(item.itemID, not item.isProtected)
            ui.items = nil
            refresh()
        end
    end)
    d.protect:SetPoint("RIGHT", d.lookup, "LEFT", -5, 0)
    ui.menu = CreateFrame("Frame", nil, f, template)
    ui.menu.rows = {}
    ui.menu:SetFrameLevel(f:GetFrameLevel()+20)
    ui.menu:EnableMouse(true)
    skin(ui.menu, true)
    ui.menu:Hide()
    f:SetScript("OnHide", function()
        if ns.InventorySort:IsRunning() then ns.InventorySort:Stop() end
        ui.sortMessage = nil
        ui.menu:Hide()
        search:ClearFocus()
        ui.items, ui.current, ui.selection = nil, nil, nil
        if ui.clock then ui.clock:Cancel(); ui.clock = nil end
    end)
    f:SetScript("OnShow", function()
        local scale = math.min(1, (UIParent:GetWidth()-12)/630, (UIParent:GetHeight()-12)/565)
        if scale > 0 then f:SetScale(scale) end
        refresh()
        if C_Timer and C_Timer.NewTicker then
            ui.clock = C_Timer.NewTicker(60, function() ns:RefreshInventoryMarket() end)
        end
    end)
end

function ui:Toggle()
    if not ns.char then return end
    if not self.frame then createPanel() end
    self.frame:SetShown(not self.frame:IsShown())
end

local events = CreateFrame("Frame")
local elapsed = 0
local function redraw(_, delta)
    elapsed = elapsed + delta
    if elapsed < .1 then return end
    events:SetScript("OnUpdate", nil)
    elapsed = 0
    refresh()
end

function ns:RefreshInventoryMarket()
    if ui.frame and ui.frame:IsShown() then
        ui.items = nil
        events:SetScript("OnUpdate", redraw)
    end
end

function ns:OnInventorySortChanged()
    if not ui.frame or not ui.frame:IsShown() then return end
    ui.sortMessage = self.InventorySort:GetStatus()
    updateSortState()
    self:RefreshInventoryMarket()
end

local launchers = {}
local function bagButton(parent)
    local header = parent and parent.TitleContainer
    if not header or not header.TitleText or launchers[parent] then return end
    -- Forever positions this container between the portrait and close button.
    -- Parenting here also puts the launcher above the native title's mouse proxy.
    local b = button(header, 78, "Inventario", function() ui:Toggle() end)
    b:SetPoint("LEFT", header, "LEFT", 2, 0)
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(14, 14)
    icon:SetPoint("CENTER")
    icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_08")
    local titleShifted = false
    local function layout()
        local width = header:GetWidth()
        if width <= 0 then return end
        local title = header.TitleText
        local free = (width - title:GetUnboundedStringWidth()) / 2
        local compact = free < 84
        b:SetSize(compact and 18 or 78, 18)
        b:SetText(compact and "" or "Inventario")
        icon:SetShown(compact)
        -- A long localized bag name may use the whole header on a narrow bag.
        if free < 24 and not titleShifted then
            title:SetPoint("LEFT", b, "RIGHT", 4, 0)
            titleShifted = true
        elseif free >= 24 and titleShifted then
            title:SetPoint("LEFT", header, "LEFT", 0, 0)
            titleShifted = false
        end
    end
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Bolsas de RutaXP")
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", GameTooltip_Hide)
    header:HookScript("OnSizeChanged", layout)
    parent:HookScript("OnShow", layout)
    layout()
    launchers[parent] = b
end

for _, event in ipairs({"PLAYER_LOGIN", "ADDON_LOADED", "BAG_OPEN", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "BAG_UPDATE_DELAYED", "BAG_UPDATE",
    "GET_ITEM_INFO_RECEIVED", "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_TURNED_IN", "PLAYER_EQUIPMENT_CHANGED",
    "PLAYER_LEVEL_UP", "SKILL_LINES_CHANGED", "LEARNED_SPELL_IN_TAB", "SPELLS_CHANGED", "GLOBAL_MOUSE_DOWN"}) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" or event == "ADDON_LOADED" or event == "BAG_OPEN" or event == "PLAYER_REGEN_ENABLED" then
        if not (InCombatLockdown and InCombatLockdown()) then
            bagButton(ContainerFrameCombinedBags)
            bagButton(ContainerFrame1)
        end
        if event == "PLAYER_REGEN_ENABLED" and ui.frame and ui.frame:IsShown() then updateSortState() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        if ui.frame and ui.frame:IsShown() then updateSortState() end
    elseif event == "GLOBAL_MOUSE_DOWN" then
        if ui.menu and ui.menu:IsVisible() and not ui.menu:IsMouseOver() and not ui.menu.anchor:IsMouseOver() then ui.menu:Hide() end
    elseif ui.frame and ui.frame:IsShown() then
        ns:RefreshInventoryMarket()
    end
end)

SLASH_RUTAXPINVENTORY1 = "/rxbolsas"
SlashCmdList.RUTAXPINVENTORY = function() ui:Toggle() end
