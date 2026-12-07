import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

from lupa.lua51 import LuaRuntime

MODULE = Path(__file__).resolve().parents[1] / "RutaXP" / "DoesItDie"


WOW = """
    ruta, RutaXPDB, SlashCmdList = {}, {}, {}
    now, target, health, combo = 100, "enemy-A", 45, 0
    function GetLocale() return "esES" end
    function GetTime() return now end
    function GetComboPoints() return combo end
    function UnitClass() return class, class end
    function UnitGUID(unit) if unit == "target" then return target end end
    function UnitExists(unit) return UnitGUID(unit) ~= nil end
    function UnitHealth() return health end
    function UnitHealthMax() return 100 end
    strlower = string.lower
    function strtrim(s) return s:match("^%s*(.-)%s*$") end
    function wipe(t) for k in pairs(t) do t[k] = nil end return t end
    local spells = {
        [348] = {"Inmolar", "Inflige 11 p. de daño de Fuego y 15 p. de daño de Fuego más durante 15 s."},
        [703] = {"Garrote", "Hace que el enemigo sangre y sufra 60 p. de daño durante 18 s. Otorga 1 punto de combo."},
        [172] = {"Corrupción", "Corrompe al objetivo, causando 40 p. de daño de las Sombras durante 12 s."},
        [1943] = {"Ruptura", "Remate que hace sangrar al objetivo. 1 punto: 24 p. de daño durante 8 s. "
            .. "2 puntos: 50 p. de daño durante 10 s. 3 puntos: 72 p. de daño durante 12 s."},
    }
    C_Spell = {
        GetSpellName = function(id) return spells[id] and spells[id][1] end,
        GetSpellDescription = function(id) return spells[id] and spells[id][2] end,
    }

    local function noop() end
    Settings = { RegisterCanvasLayoutCategory = noop, RegisterAddOnCategory = noop }
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, message) error(message) end }
    CreateColor = noop
    local frames, frame = {}, {}
    function frame:RegisterEvent(event, unit) self.events[event] = unit or true end
    frame.RegisterUnitEvent = frame.RegisterEvent
    function frame:UnregisterEvent(event) self.events[event] = nil end
    function frame:SetScript(key, fn) self[key] = fn end
    function frame:GetScript(key) return self[key] end
    function frame:SetMinMaxValues(low, high) self.maximum = high end
    function frame:SetValue(value) self.value = value end
    function frame:SetShown(shown) self.shown = shown end
    function frame:Hide() self.shown = false end
    function frame:Show() self.shown = true end
    function frame:GetFrameStrata() return "MEDIUM" end
    function frame:GetFrameLevel() return 1 end
    function frame:CreateTexture() return setmetatable({}, frame) end
    frame.CreateFontString, frame.CreateAnimation, frame.CreateAnimationGroup =
        frame.CreateTexture, frame.CreateTexture, frame.CreateTexture
    frame.GetStatusBarTexture = frame.CreateTexture
    frame.__index = function(_, key) return frame[key] or (key:match("^[A-Z]") and noop) end
    function CreateFrame(kind, name, parent)
        local f = setmetatable({events = {}}, frame)
        frames[#frames + 1] = f
        if name then _G[name] = f end
        if parent and parent == DoesItDieSkull and kind == "StatusBar" then skullBar = f end
        return f
    end
    TargetFramePortrait, TargetFrameHealthBar, GameFontNormalSmall = CreateFrame(), CreateFrame(), CreateFrame()
    function fire(event, ...)
        for _, f in ipairs(frames) do
            local filter = f.events[event]
            if filter and (filter == true or filter == ...) then f:OnEvent(event, ...) end
        end
    end
"""


def load_module(player_class, before_load=""):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(WOW)
    g = lua.globals()
    g["class"] = player_class
    lua.execute(before_load)
    lua.execute((MODULE.parent / "Suite.lua").read_text("utf-8-sig"), "RutaXP", g.ruta)
    for script in ET.parse(MODULE / "DoesItDie.xml").iterfind(".//{*}Script"):
        path = MODULE / script.attrib["file"]
        lua.execute(path.read_text(encoding="utf-8-sig"), "RutaXP", g.ruta, name=path.name)
    g.fire("ADDON_LOADED", "RutaXP")
    return g


class DoesItDieTests(unittest.TestCase):
    def test_burn_excludes_immediate_damage_and_combines_with_other_effects(self):
        g = load_module("WARLOCK")
        g.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 348)
        self.assertEqual(g.DoesItDie.GetRemainingDamage("target"), (15, 1))
        self.assertEqual(g.DoesItDie.GetDoTs("target")[1].school, 4)
        g.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-2", 172)
        self.assertEqual(g.DoesItDie.GetRemainingDamage("target"), (55, 2))
        self.assertEqual((g.skullBar.value, g.skullBar.maximum), (55, 45))

    def test_garrote_and_spanish_defaults_with_no_standalone_addon(self):
        g = load_module("ROGUE", """
            C_AddOns = { GetAddOnInfo=function() return nil end, GetAddOnEnableState=function() return 2 end }
            DoesItDieDB = {showSkull=false}
            RutaXPDB.otherSetting = "untouched"
        """)
        g.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 703)
        self.assertEqual(g.DoesItDie.GetRemainingDamage("target"), (60, 1))
        self.assertEqual(g.ruta.DoesItDie.locale.T("Raid skull"), "Calavera de banda")
        db = g.RutaXPDB.doesItDie
        self.assertTrue(db.showSkull and db.showMarkers)
        self.assertEqual(db.skullIcon, "skull")
        self.assertFalse(db.partyDots or db.execShow or db.nativeProcs)
        self.assertFalse(g.DoesItDieDB.showSkull)
        self.assertEqual(g.RutaXPDB.otherSetting, "untouched")

    def test_menu_uses_same_panel_as_did_and_preserves_settings(self):
        g = load_module("ROGUE", """
            RutaXPDB.doesItDie = {skullIcon="check", showMarkers=false}
            function launched() opens=(opens or 0)+1 end
        """)
        self.assertEqual(g.SLASH_DOESITDIE1, "/did")
        self.assertEqual(g.ruta.DoesItDie.db.skullIcon, "check")
        self.assertFalse(g.ruta.DoesItDie.db.showMarkers)
        g.ruta.DoesItDie.openOptions = g.launched
        for command in ("daño", "dano"):
            self.assertTrue(g.ruta.HandleSuiteCommand(g.ruta, command))
        g.SlashCmdList.DOESITDIE("")
        self.assertEqual(g.opens, 3)

    def test_active_external_copy_owns_frames_settings_and_menu(self):
        for setup in (
            'DoesItDie = {API_VERSION=9}',
            'C_AddOns = {GetAddOnInfo=function() return "DoesItDie" end, GetAddOnEnableState=function() return 2 end}',
        ):
            with self.subTest(setup=setup):
                g = load_module("ROGUE", setup)
                self.assertIsNone(g.ruta.DoesItDie)
                self.assertIsNone(g.DoesItDieSkull)
                self.assertIsNone(g.RutaXPDB.doesItDie)
                self.assertIsNone(g.SlashCmdList.DOESITDIE)
                calls = []
                g.SlashCmdList.DOESITDIE = calls.append
                self.assertTrue(g.ruta.HandleSuiteCommand(g.ruta, "daño"))
                self.assertEqual(calls, [""])

    def test_corruption_cast_tick_target_change_and_expiry(self):
        g = load_module("WARLOCK")
        api = g.DoesItDie
        g.fire("UNIT_SPELLCAST_START", "player", "cast-0", 172)
        self.assertEqual(api.GetRemainingDamage("target"), (0, 0))
        g.fire("UNIT_SPELLCAST_INTERRUPTED", "player", "cast-0", 172)

        g.RutaXPDB.doesItDie.estimateDuringCast = True
        g.fire("UNIT_SPELLCAST_START", "player", "cast-1", 172)
        self.assertTrue(api.GetDoTs("target")[1].provisional)
        g.fire("UNIT_SPELLCAST_INTERRUPTED", "player", "cast-1", 172)
        self.assertEqual(api.GetRemainingDamage("target"), (0, 0))

        g.fire("UNIT_SPELLCAST_START", "player", "cast-2", 172)
        g.now = 102
        g.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-2", 172)
        dot = api.GetDoTs("target")[1]
        self.assertEqual((dot.name, dot.school, dot.provisional, dot.expiresAt), ("Corrupción", 32, False, 114))
        self.assertEqual(api.GetRemainingDamage("target"), (40, 1))
        # WoW compares the bar's value (damage) with its maximum (current health).
        self.assertEqual((g.skullBar.value, g.skullBar.maximum), (40, 45))
        g.now, g.health = 105, 30
        g.fire("UNIT_COMBAT", "target", "WOUND", "", 11, 32)
        g.ruta.DoesItDie.refresh()
        self.assertEqual(api.GetRemainingDamage("target"), (33, 1))
        self.assertEqual((g.skullBar.value, g.skullBar.maximum), (33, 30))
        self.assertTrue(g.DoesItDieSkull.shown)

        g.target = "enemy-B"
        g.fire("PLAYER_TARGET_CHANGED")
        self.assertEqual(api.GetRemainingDamage("target"), (0, 0))
        self.assertFalse(g.DoesItDieSkull.shown)
        g.target = "enemy-A"
        g.fire("PLAYER_TARGET_CHANGED")
        self.assertEqual(api.GetRemainingDamage("target"), (33, 1))
        g.now = 115
        g.ruta.DoesItDie.refresh()
        self.assertEqual(api.GetRemainingDamage("target"), (0, 0))
        self.assertFalse(g.DoesItDieSkull.shown)

    def test_rupture_uses_combo_points_at_send_and_two_second_ticks(self):
        g = load_module("ROGUE")
        g.combo = 2
        g.fire("UNIT_SPELLCAST_SENT", "player", "", "cast-1", 1943)
        g.combo = 0
        g.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 1943)
        dot = g.DoesItDie.GetDoTs("target")[1]
        self.assertEqual((dot.name, dot.school, dot.damage, dot.expiresAt), ("Ruptura", 1, 50, 110))
        g.now = 102
        g.fire("UNIT_COMBAT", "target", "WOUND", "", 10, 1)
        self.assertEqual(g.DoesItDie.GetRemainingDamage("target"), (40, 1))
