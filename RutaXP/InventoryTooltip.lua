local _, ns = ...

-- Blizzard rebuilds the tooltip when its bag slot changes. Read that exact slot,
-- including its item variant, without triggering an auction search on hover.
local function addBagAdvice(tooltip, bag, slot)
    if not ns.char or (type(ns.char.inventory) == "table" and ns.char.inventory.showBagTooltip == false) then return end
    if tooltip:IsForbidden() or not tooltip:IsShown() then return end
    if issecretvalue and (issecretvalue(bag) or issecretvalue(slot)) then return end
    if type(bag) ~= "number" or type(slot) ~= "number" or slot < 1 then return end
    local lastBag = NUM_TOTAL_BAG_FRAMES or (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or NUM_BAG_SLOTS or 4
    if bag ~= KEYRING_CONTAINER and (bag < 0 or bag > lastBag) then return end
    local item = ns.Inventory:GetItem(bag, slot)
    if not item then return end
    local advice = ns.Inventory.adviceLabels[item.advice]
    if advice then
        tooltip:AddLine("RutaXP · " .. advice, 1, .82, .4)
        if item.reason then tooltip:AddLine(item.reason, .84, .87, .91, true) end
    end
    if not item.bound then
        local quote = ns:GetInventoryMarketText(item)
        if quote then tooltip:AddLine(quote, .70, .86, 1, true) end
    end
    tooltip:Show()
end

local function attach()
    if not GameTooltip or not GameTooltip.SetBagItem or not hooksecurefunc then return false end
    hooksecurefunc(GameTooltip, "SetBagItem", addBagAdvice)
    return true
end

if not attach() then
    local loader = CreateFrame("Frame")
    loader:RegisterEvent("ADDON_LOADED")
    loader:SetScript("OnEvent", function(self)
        if attach() then self:UnregisterAllEvents() end
    end)
end
