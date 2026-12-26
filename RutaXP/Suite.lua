local _, ns = ...
local modules = {}

-- Each native chunk receives the same private table as its siblings, just as
-- it would when WoW loads that addon's individual TOC.
function RutaXPModuleContext(name)
    if not modules[name] then
        modules[name] = {}
    end
    return name, modules[name]
end

function ns.GetEmbeddedModule(name)
    return modules[name]
end

local entries = {
    {key="guias", label="Guías de RutaXP", icon="INV_Misc_Book_09"},
    {key="mapa", label="Mapa del mundo", icon="INV_Misc_Map_01"},
    {key="mazmorras", label="Diario de mazmorras", icon="INV_Misc_Book_11", module="ForeverDungeonJournal"},
    {key="talentos", label="Guía de talentos", icon="Ability_Marksmanship"},
    {key="inventario", label="Organizador de inventario", icon="INV_Misc_Bag_08"},
    {key="dano", label="Daño periódico", icon="Ability_Rogue_Rupture"},
    {key="agro", label="Agro del objetivo", icon="Ability_Physical_Taunt"},
}

local function open(entry)
    if entry.module and not modules[entry.module] then
        ns:Print("Para activar «" .. entry.label .. "», cierra WoW y ejecuta Instalar_Suite_RutaXP.exe en Interface/AddOns/RutaXP.")
        return
    end
    if entry.key == "talentos" then
        ns.Talents.TogglePanel(true)
    elseif entry.key == "inventario" then
        ns.InventoryUI:Toggle()
    elseif entry.key == "agro" then
        ns.Threat:Toggle()
    elseif entry.key == "dano" then
        if not (SlashCmdList and SlashCmdList.DOESITDIE) then
            ns:Print("El panel de daño periódico aún no está disponible.")
            return
        end
        SlashCmdList.DOESITDIE("")
    elseif entry.key == "mapa" then
        if not (WorldMapFrame and WorldMapFrame:IsShown()) then ToggleWorldMap() end
    elseif entry.key == "mazmorras" and ForeverDungeonJournal_Toggle then
        if not (ForeverDungeonJournalFrame and ForeverDungeonJournalFrame:IsShown()) then ForeverDungeonJournal_Toggle() end
    elseif entry.key == "guias" then
        ns.OpenGuideLibrary()
    else
        ns:Print("El diario de mazmorras todavía está cargando."); return
    end
    if ns.suiteWindow then ns.suiteWindow:Hide() end
end

local function showMenu()
    if ns.suiteWindow then
        ns.suiteWindow:SetShown(not ns.suiteWindow:IsShown())
        return
    end
    local panel = CreateFrame("Frame", "RutaXPSuiteWindow", UIParent, "BasicFrameTemplateWithInset")
    panel:SetSize(300, 48 + #entries * 49)
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")
    panel.TitleText:SetText("RutaXP")
    panel:EnableMouse(true)
    panel:SetMovable(true)
    panel:SetClampedToScreen(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    for index, entry in ipairs(entries) do
        local button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
        button:SetPoint("TOPLEFT", 20, -36 - (index-1)*49)
        button:SetSize(260, 42)
        button:SetText(entry.label)
        local icon = button:CreateTexture(nil, "ARTWORK")
        icon:SetSize(26, 26)
        icon:SetPoint("LEFT", 10, 0)
        icon:SetTexture("Interface\\Icons\\" .. entry.icon)
        button:SetScript("OnClick", function() open(entry) end)
    end
    ns.suiteWindow = panel
    if UISpecialFrames then table.insert(UISpecialFrames, "RutaXPSuiteWindow") end
    panel:Show()
end

function ns:HandleSuiteCommand(command, rest)
    if command == "" then showMenu(); return true end
    if command == "guia" or command == "guía" then ns.ToggleGuidePanel(); return true end
    if command == "zona" then ns.ActivateZoneGuide(); return true end
    if command == "plan" and self.DungeonPlanner then self.DungeonPlanner:Resume(); return true end
    if command == "repetir" and self.DungeonPlanner then self.DungeonPlanner:Repeat(rest or ""); return true end
    if command == "guías" then command = "guias" end
    if command == "daño" then command = "dano" end
    for _, entry in ipairs(entries) do
        if command == entry.key then open(entry); return true end
    end
end

function RutaXPSuite_OnClick() showMenu() end
