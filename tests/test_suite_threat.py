"""Exercise the actual portrait overlay and its controls against a simulated WoW host."""
import unittest

from lupa.lua51 import LuaRuntime

from test_addon import ADDON, UI_STUBS


WOW = UI_STUBS + r"""
    ns = {char={}, StyleJourneyCard=function() end, SetJourneyEmblem=function() end}
    UISpecialFrames, STANDARD_TEXT_FONT = {}, "Friz"
    local frames, create = {}, CreateFrame
    function CreateFrame(kind, name, parent)
        local f = create()
        f.kind, f.parent = kind, parent
        if name then _G[name] = f end
        frames[#frames+1] = f
        return f
    end
    function methods:CreateFontString() return CreateFrame("FontString",nil,self) end
    function methods:SetTextColor(r,g,b) self.r,self.g,self.b = r,g,b end
    function methods:SetPoint(...) self.anchor = {...} end
    function methods:ClearAllPoints() self.anchor = nil end
    function methods:GetEffectiveScale() return self.scale or 1 end
    function methods:IsVisible() return self.shown and (not self.parent or self.parent:IsVisible()) end
    function methods:SetFont() return true end
    AnchorUtil = {CreateAnchor=function(...) return {...} end}
    function methods:SetMenuAnchor(anchor) self.menuAnchor = anchor end
    function methods:SetupMenu(callback) self.menu = callback end
    function choose(option)
        local clicked = false
        local function radio(_,text,selected,select,value)
            if text == option then
                assert(not clicked and not selected(value))
                select(value)
                assert(selected(value))
                clicked = true
            end
        end
        for _,f in ipairs(frames) do
            if f.menu and f.enabled and f:IsVisible() then f:menu({CreateRadio=radio}) end
        end
        assert(clicked)
    end
    function fire(event, unit)
        for _,f in ipairs(frames) do
            if f.events[event] then f.scripts.OnEvent(f,event,unit) end
        end
    end
    local timers = {}
    C_Timer = {NewTicker=function(_,fn)
        local timer = {Cancel=function(self) self.off=true end, run=fn}
        timers[#timers+1] = timer
        return timer
    end}
    function tick()
        for _,t in ipairs(timers) do if not t.off then t:run() end end
    end

    TargetFrame = CreateFrame("Frame",nil,UIParent)
    portrait = CreateFrame("Texture",nil,TargetFrame)
    portrait:SetSize(58,58)
    TargetFrame.TargetFrameContainer = {Portrait=portrait}
    WorldMapFrame = CreateFrame("Frame",nil,UIParent)
    WorldMapFrame:Hide()
    function badge()
        for _,f in ipairs(frames) do
            if f.kind=="FontString" and f:IsVisible() and f:GetText():match("^%d+%%$") then
                local node = f
                while node do
                    if node.anchor and node.anchor[2]==portrait then return f end
                    node = node.parent
                end
            end
        end
    end
    function checkbox()
        for _,f in ipairs(frames) do
            if f.kind=="CheckButton" and f:IsVisible() then return f end
        end
    end
    mob, scaled, raw, status, tanking = "enemy-A", 46, 60, 0, false
    secret = {}
    function issecretvalue(value) return value == secret end
    function UnitExists(unit) return unit == "player" or (unit == "target" and mob ~= nil) end
    function UnitCanAttack(a,b) return a=="player" and b=="target" and not friendly end
    function UnitIsPlayer(unit) return unit=="player" or enemyPlayer == true end
    function UnitIsDeadOrGhost(unit) return (unit=="player" and dead) or (unit=="target" and killed) or false end
    function UnitDetailedThreatSituation(a,b)
        assert(a=="player" and b=="target")
        if unavailable then return end
        return tanking, status, scaled, raw, 4300
    end
"""


class PortraitThreatTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(WOW)
        self.g = self.lua.globals()
        for name in ("Suite.lua", "Threat.lua"):
            self.lua.execute((ADDON / name).read_text(encoding="utf-8-sig"), "RutaXP", self.g.ns, name=name)
        self.g.fire("PLAYER_LOGIN")
        self.g.fire("PLAYER_ENTERING_WORLD")
        self.g.fire("PLAYER_TARGET_CHANGED")

    def test_scaled_percentage_and_default_warning_on_portrait(self):
        g = self.g
        for value in (46, 84, 85, 99, 100):
            with self.subTest(percent=value):
                g.scaled, g.raw = value, 110
                g.tanking, g.status = value == 100, 3 if value == 100 else 0
                g.fire("UNIT_THREAT_LIST_UPDATE", "target")
                label = g.badge()
                self.assertEqual(label.text, f"{value}%")
                if value < 85:
                    self.assertGreater(label.g, label.r)
                elif value < 100:
                    self.assertGreater(label.r, label.g)
                    self.assertGreater(label.g, .65)
                else:
                    self.assertGreater(label.r, label.g * 1.5)

    def test_switch_and_lost_or_restricted_threat_never_leave_the_last_number(self):
        g = self.g
        self.assertEqual(g.badge().text, "46%")
        g.mob, g.unavailable = "enemy-B", True
        g.fire("PLAYER_TARGET_CHANGED")
        self.assertIsNone(g.badge())
        g.unavailable, g.scaled = False, 91
        g.fire("UNIT_THREAT_LIST_UPDATE", "target")
        self.assertEqual(g.badge().text, "91%")
        for reading in (None, g.secret):
            g.scaled = reading
            g.fire("UNIT_THREAT_LIST_UPDATE", "target")
            self.assertIsNone(g.badge())
        g.scaled, g.tanking, g.status = g.secret, g.secret, g.secret
        g.fire("UNIT_THREAT_LIST_UPDATE", "target")
        self.assertIsNone(g.badge())

    def test_hide_on_death_and_invalid_targets(self):
        g = self.g
        for flag in ("friendly", "enemyPlayer", "killed", "dead"):
            with self.subTest(flag=flag):
                g[flag] = True
                g.fire("PLAYER_DEAD" if flag == "dead" else "PLAYER_TARGET_CHANGED")
                self.assertIsNone(g.badge())
                g[flag] = False
                g.fire("PLAYER_TARGET_CHANGED")
                self.assertEqual(g.badge().text, "46%")
        g.mob = None
        g.fire("PLAYER_TARGET_CHANGED")
        self.assertIsNone(g.badge())

    def test_resizing_and_crossing_into_melee_update_without_an_attack(self):
        self.lua.execute("""
            local f = badge()
            TargetFrame:SetScale(1.25)
            scaled = 85.9
            tick()
            assert(badge() == f and f.parent.scale == 1.25 and f:GetText() == "85%")
            scaled = 99.99
            tick()
            assert(f:GetText() == "99%")
            status, tanking = 2, true
            tick()
            assert(f:GetText() == "100%" and f.g < .5)
            fire("PLAYER_REGEN_ENABLED")
            tick()
            assert(not badge())
        """)

    def test_overlay_tracks_map_and_target_frame_visibility(self):
        g = self.g
        for frame in (g.WorldMapFrame, g.TargetFrame):
            frame.SetShown(frame, not frame.shown)
            g.tick()
            self.assertIsNone(g.badge())
            frame.SetShown(frame, not frame.shown)
            g.tick()
            self.assertEqual(g.badge().text, "46%")

    def test_only_risk_and_custom_threshold_belong_to_current_character(self):
        self.lua.execute("""
            first = ns.char
            first.threat = {enabled=true, onlyRisk=true, threshold=90, position="top"}
            scaled = 89
            ns.Threat:Refresh()
            assert(not badge())
            scaled = 90
            fire("UNIT_THREAT_LIST_UPDATE","target")
            assert(badge().text == "90%")
            scaled = 60
            ns.char = {}
            ns.Threat:Refresh()
            assert(badge().text == "60%")
            ns.char = first
            ns.Threat:Refresh()
            assert(not badge())
        """)

    def test_agro_command_and_disable_from_panel(self):
        self.lua.execute("""
            assert(ns:HandleSuiteCommand("agro"))
            local show = checkbox()
            assert(show:GetChecked())
            show:SetChecked(false)
            Click(show)
            assert(ns.char.threat.enabled == false and not badge())
            fire("UNIT_THREAT_LIST_UPDATE","target")
            tick()
            assert(not badge())
            assert(ns:HandleSuiteCommand("agro") and not checkbox())
            assert(ns:HandleSuiteCommand("agro") and not checkbox():GetChecked())
            show:SetChecked(true)
            Click(show)
            assert(badge().text == "46%")
        """)

    def test_select_position_and_warning_from_panel(self):
        self.lua.execute("""
            assert(ns:HandleSuiteCommand("agro"))
            local f = badge()
            local function offset()
                local anchor = f.parent.anchor
                assert(anchor[2] == portrait and anchor[3] == "CENTER")
                return anchor[5]
            end
            assert(offset() < 0)
            choose("Centro")
            assert(offset() == 0)
            choose("Arriba")
            assert(offset() > 0)
            choose("Abajo")
            assert(offset() < 0)
            scaled = 89
            fire("UNIT_THREAT_SITUATION_UPDATE","player")
            assert(f.r > f.g)
            choose("90%")
            assert(f.g > f.r and ns.char.threat.threshold == 90)
        """)
