local _, ns = ...
local scan = {}
ns.InventoryScan = scan
local active, sending
local freshFor = 60

function scan:Progress()
    if active then return active.index - 1, #active.queue end
end

function scan:Stop(message)
    if not active then return end
    local waiting = active.waiting
    active = nil
    if waiting then ns:CancelInventoryMarketQuote(waiting) end
    if message then ns:Print(message) end
    ns:RefreshInventoryMarket()
end

local function canScan(item)
    if item.bound or item.isLocked or not item.itemID then return false end
    if C_AuctionHouse.IsSellItemValid and ItemLocation then
        local location = ItemLocation:CreateFromBagAndSlot(item.bag, item.slot)
        local ok, sellable = pcall(C_AuctionHouse.IsSellItemValid, location, false)
        return ok and sellable
    end
    return true
end

local function advance(run)
    if run ~= active or run.waiting then return end
    if not ns:IsInventoryAuctionOpen() or (InCombatLockdown and InCombatLockdown()) then
        scan:Stop()
        return
    end
    while run.index <= #run.queue do
        local entry = run.queue[run.index]
        -- A bag sort, sale or trade may have replaced this slot since the scan began.
        local item = ns.Inventory:GetItem(entry.bag, entry.slot)
        if item and canScan(item) and ns:GetInventoryMarketKey(item) == entry.key then
            run.waiting = entry.key
            sending = true
            local ok, message, reason = ns:RequestInventoryMarketQuote(item)
            sending = false
            if ok then return end
            run.waiting = nil
            if reason == "throttled" then
                if GetTime() - run.lastProgress > 30 then
                    scan:Stop("La subasta sigue ocupada. Puedes volver a valorar las bolsas cuando quede libre.")
                else
                    local _, delay = ns:GetInventoryMarketScanState()
                    C_Timer.After(math.max(.5, delay or 1), function() advance(run) end)
                end
                return
            elseif reason ~= "invalid" then
                scan:Stop(message)
                return
            end
        end
        run.index = run.index + 1
    end
    scan:Stop(("Valoración terminada. Se han consultado %d de %d objetos."):format(run.quoted, #run.queue))
end

function ns:OnInventoryMarketQueryDone(success, queryID)
    local run = active
    if not run or run.waiting ~= queryID then return end
    if not success then
        scan:Stop("Valoración interrumpida. Puedes reintentar las consultas pendientes.")
        return
    end
    run.index, run.quoted = run.index + 1, run.quoted + 1
    run.lastProgress, run.waiting = GetTime(), nil
    self:RefreshInventoryMarket()
    C_Timer.After(0, function() advance(run) end)
end

function scan:Start()
    if active then return false, "Ya se están valorando las bolsas." end
    if InCombatLockdown and InCombatLockdown() then return false, "Termina el combate para valorar las bolsas." end
    local state = ns:GetInventoryMarketScanState()
    if state == "closed" then return false, "Abre una casa de subastas para valorar tus bolsas." end
    if state ~= "ready" and state ~= "throttled" then
        return false, "La subasta aún no está disponible para valorar las bolsas."
    end
    local now = GetServerTime and GetServerTime() or time()
    local queue, seen = {}, {}
    for _, item in ipairs(ns.Inventory:ListItems()) do
        if canScan(item) then
            local key = ns:GetInventoryMarketKey(item)
            if key and not seen[key] then
                seen[key] = true
                local quote = ns:GetInventoryMarketQuote(item)
                local age = quote and now - quote.seenAt
                if not age or age < 0 or age >= freshFor then
                    queue[#queue+1] = {bag=item.bag, slot=item.slot, key=key}
                end
            end
        end
    end
    if #queue == 0 then return false, "No hay objetos subastables pendientes de valorar." end
    active = {queue=queue, index=1, quoted=0, lastProgress=GetTime()}
    local run = active
    ns:RefreshInventoryMarket()
    C_Timer.After(0, function() advance(run) end)
    return true
end

local function otherSearch()
    if active and not sending then scan:Stop("Valoración pausada por otra búsqueda. Puedes reanudarla desde Inventario.") end
end

local events = CreateFrame("Frame")
events:RegisterEvent("AUCTION_HOUSE_SHOW")
events:RegisterEvent("AUCTION_HOUSE_CLOSED")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:SetScript("OnEvent", function(self, event)
    if event == "AUCTION_HOUSE_SHOW" then
        if C_AuctionHouse and hooksecurefunc then
            for _, method in ipairs({"SendSearchQuery", "SendSellSearchQuery", "SendBrowseQuery"}) do
                if C_AuctionHouse[method] then hooksecurefunc(C_AuctionHouse, method, otherSearch) end
            end
            self:UnregisterEvent(event)
        end
    else
        scan:Stop()
    end
end)
