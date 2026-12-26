local _, ns = ...
local Threat = {}
ns.Threat = Threat

local positions = {
    bottom = {label="Abajo", x=-5, y=-12},
    center = {label="Centro", x=0, y=0},
    top = {label="Arriba", x=0, y=12},
}
local colors = {{0.62, 1, 0.60}, {1, 0.86, 0.23}, {1, 0.39, 0.34}}

local function settings()
    if not ns.char then return end
    if type(ns.char.threat) ~= "table" then ns.char.threat = {} end
    local db = ns.char.threat
    db.enabled = db.enabled ~= false
    db.onlyRisk = db.onlyRisk == true
    if not positions[db.position] then db.position = "bottom" end
    local t = db.threshold
    if type(t) ~= "number" or t < 70 or t > 95 or t % 5 ~= 0 then db.threshold = 85 end
    return db
end

-- Only use the player's scaled pull threshold. The raw percentage compares
-- threat totals and can reach 100 before the enemy actually switches targets.
local function readThreat()
    if not UnitExists("target") or not UnitCanAttack("player", "target") or UnitIsPlayer("target")
        or UnitIsDeadOrGhost("target") or UnitIsDeadOrGhost("player") then return end
    local tank, status, scaled = UnitDetailedThreatSituation("player", "target")
    if issecretvalue and (issecretvalue(scaled) or issecretvalue(tank) or issecretvalue(status)) then return end
    if type(scaled) ~= "number" or scaled < 0 or scaled ~= scaled or scaled == math.huge then return end
    if tank or status == 2 or status == 3 then return 100 end
    return math.min(99, math.floor(scaled))
end

-- Keep the overlay separate from Blizzard's secure buttons. In Forever the
-- damage marker and skull draw at MEDIUM/1001–1007 above the default portrait.
local events = CreateFrame("Frame")
local badge, text, anchor, offset, ticker
local function clear()
    if badge then badge:Hide() end
    if ticker then ticker:Cancel(); ticker = nil end
end

local function draw(percent, db)
    local tf = TargetFrame
    local portrait = tf and ((tf.TargetFrameContainer and tf.TargetFrameContainer.Portrait)
        or TargetFramePortrait or tf.portrait)
    local state = percent == 100 and 3 or (percent >= db.threshold and 2 or 1)
    if (db.onlyRisk and state == 1) or not portrait or not tf:IsVisible()
        or (portrait.IsVisible and not portrait:IsVisible())
        or (WorldMapFrame and WorldMapFrame:IsShown()) then
        if badge then badge:Hide() end
        return
    end
    if not badge then
        badge = CreateFrame("Frame", nil, UIParent)
        badge:SetSize(38, 14)
        badge:SetFrameStrata("MEDIUM")
        badge:SetFrameLevel(1010)
        badge:EnableMouse(false)
        text = badge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        text:SetPoint("CENTER")
        text:SetFont(STANDARD_TEXT_FONT, 11, "OUTLINE")
    end
    local scale = tf:GetEffectiveScale() / UIParent:GetEffectiveScale()
    if badge.targetScale ~= scale then
        badge:SetScale(scale)
        badge.targetScale = scale
    end
    local pos = positions[db.position]
    if portrait ~= anchor or pos ~= offset then
        badge:ClearAllPoints()
        badge:SetPoint("CENTER", portrait, "CENTER", pos.x, pos.y)
        anchor, offset = portrait, pos
    end
    if badge.percent ~= percent or badge.state ~= state then
        text:SetText(percent .. "%")
        text:SetTextColor(unpack(colors[state]))
        badge.percent, badge.state = percent, state
    end
    badge:Show()
end

local function refresh() Threat:Refresh() end
function Threat:Refresh()
    local db = settings()
    if not db or not db.enabled or not UnitDetailedThreatSituation then return clear() end
    local ok, percent = pcall(readThreat)
    if not ok or not percent then return clear() end
    draw(percent, db)
    -- Moving between ranged and melee range can change scaled threat even
    -- without an attack. Poll only while this target has a readable value.
    if not ticker then ticker = C_Timer.NewTicker(0.2, refresh) end
end

for _, event in ipairs({"PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD",
    "PLAYER_TARGET_CHANGED", "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_REGEN_ENABLED",
    "PLAYER_REGEN_DISABLED", "UNIT_THREAT_LIST_UPDATE", "UNIT_THREAT_SITUATION_UPDATE"}) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function(_, event, unit)
    if event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_DEAD" or event == "PLAYER_REGEN_ENABLED" then
        clear()
    elseif (event ~= "UNIT_THREAT_LIST_UPDATE" and event ~= "UNIT_THREAT_SITUATION_UPDATE")
        or (issecretvalue and issecretvalue(unit)) or unit == "player" or unit == "target" or not unit then
        refresh()
    end
end)

local function card(panel, gold)
    local frame = CreateFrame("Frame", nil, panel, BackdropTemplateMixin and "BackdropTemplate" or nil)
    if frame.SetBackdrop then
        frame:SetBackdrop(ns.JourneyCardBackdrop)
        ns.StyleJourneyCard(frame, gold)
    end
    return frame
end

local function label(parent, caption, font)
    local region = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    region:SetText(caption)
    return region
end

local function createPanel()
    local panel = CreateFrame("Frame", "RutaXPThreatPanel", UIParent)
    panel:SetSize(360, 221)
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")
    panel:SetClampedToScreen(true)
    panel:EnableMouse(true)
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    table.insert(UISpecialFrames, "RutaXPThreatPanel")
    local header = card(panel, true)
    header:SetPoint("TOPLEFT", 24, -4)
    header:SetPoint("TOPRIGHT", -4, -4)
    header:SetHeight(48)
    local emblem = header:CreateTexture(nil, "OVERLAY")
    emblem:SetPoint("CENTER", header, "LEFT", 6, 0)
    ns.SetJourneyEmblem(emblem)
    label(header, "RutaXP · Agro del objetivo", "GameFontNormalLarge"):SetPoint("LEFT", 40, 0)
    local close = CreateFrame("Button", nil, header, "UIPanelCloseButton")
    close:SetPoint("RIGHT", -4, 0)
    close:SetScript("OnClick", function() panel:Hide() end)

    local body = card(panel)
    body:SetPoint("TOPLEFT", 8, -56)
    body:SetPoint("BOTTOMRIGHT", -4, 4)
    local function save(key, value)
        settings()[key] = value
        panel:Render()
        refresh()
    end
    local function check(key, caption, y)
        local b = CreateFrame("CheckButton", nil, body, "UICheckButtonTemplate")
        b:SetSize(26, 26)
        b:SetPoint("TOPLEFT", 11, y)
        b:SetHitRectInsets(0, -238, 0, 0)
        label(b, caption):SetPoint("LEFT", b, "RIGHT", 3, 0)
        b:SetScript("OnClick", function(self) save(key, not not self:GetChecked()) end)
        return b
    end
    local function selectValue(key, caption, y, choices, format)
        local b = CreateFrame("DropdownButton", nil, body, "UIPanelButtonTemplate")
        b:SetSize(103, 25)
        b:SetPoint("TOPRIGHT", -16, y)
        label(body, caption):SetPoint("LEFT", body, "TOPLEFT", 16, y - 12)
        b:SetMenuAnchor(AnchorUtil.CreateAnchor("TOPRIGHT", b, "BOTTOMRIGHT", 0, -2))
        local function selected(value) return settings()[key] == value end
        local function choose(value) save(key, value) end
        b:SetupMenu(function(_, menu)
            for _, value in ipairs(choices) do
                menu:CreateRadio(format(value), selected, choose, value)
            end
        end)
        b:HookScript("OnHide", function(self) self:CloseMenu() end)
        return b
    end
    local function percent(value) return value .. "%" end
    local function place(key) return positions[key].label end
    local enabled = check("enabled", "Mostrar el agro en el retrato", -12)
    local risk = check("onlyRisk", "Solo cuando haya riesgo", -47)
    local threshold = selectValue("threshold", "Avisarme a partir del", -84, {70,75,80,85,90,95}, percent)
    local position = selectValue("position", "Posición en el retrato", -120, {"bottom","center","top"}, place)
    function panel:Render()
        local db = settings()
        enabled:SetChecked(db.enabled)
        risk:SetChecked(db.onlyRisk)
        risk:SetEnabled(db.enabled)
        threshold:SetEnabled(db.enabled)
        position:SetEnabled(db.enabled)
        threshold:SetText(percent(db.threshold))
        position:SetText(place(db.position))
    end
    return panel
end

function Threat:Toggle()
    if not ns.char then return end
    if self.panel and self.panel:IsShown() then return self.panel:Hide() end
    self.panel = self.panel or createPanel()
    self.panel:Render()
    self.panel:Show()
end
