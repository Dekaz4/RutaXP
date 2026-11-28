"""The Forever bag classifier distinguishes permanent proficiencies from temporary requirements."""
import unittest

from lupa.luajit21 import LuaRuntime

from test_addon import ADDON


class EquipmentAdviceTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            ns={}; class="ROGUE"; level=30
            function UnitClass() return "Clase", class end
            function UnitLevel() return level end
            Enum={TooltipDataLineType={UsageRequirement=43, ItemSpellTriggerOnEquip=45},
                  TooltipDataUsageRequirementType={RaceClass=0,Level=5}}
            ITEM_CLASSES_ALLOWED="Clases: %s"; tooltipReads=0
            lines={{type=22, leftText="Pieza"}, {type=31, leftText="Nivel de objeto"}}
            C_TooltipInfo={GetHyperlink=function(link)
                tooltipReads=tooltipReads+1; return {lines=lines} end}
            C_Item={GetItemSpell=function() end}
        """)
        self.g = self.lua.globals()
        self.lua.execute((ADDON / "InventoryEquipment.lua").read_text(encoding="utf-8"), "RutaXP", self.g.ns)
        self.lua.execute("""
            function advice(kind,sub,slot,extra)
                local row={itemID=77777,classID=kind,subclassID=sub,equipLoc=slot}
                for k,v in pairs(extra or {}) do row[k]=v end
                local action=ns.InventoryEquipmentAdvice(row)
                return action
            end
        """)

    def check(self, cls, kind, sub, slot, expected):
        self.g["class"] = cls
        self.assertEqual(self.g.advice(kind, sub, slot), expected, (cls, kind, sub, slot))

    def test_forever_weapon_competencies_and_offhand(self):
        for cls, sub, slot, expected in [
            ("ROGUE", 0, "INVTYPE_WEAPON", None), ("ROGUE", 1, "INVTYPE_2HWEAPON", "sell"),
            ("WARLOCK", 4, "INVTYPE_WEAPON", "sell"), ("WARLOCK", 7, "INVTYPE_WEAPON", None),
            ("WARRIOR", 19, "INVTYPE_RANGEDRIGHT", "sell"), ("PRIEST", 19, "INVTYPE_RANGEDRIGHT", None),
            ("PALADIN", 7, "INVTYPE_WEAPONOFFHAND", "sell"), ("PALADIN", 7, "INVTYPE_WEAPONMAINHAND", None),
            ("DRUID", 6, "INVTYPE_2HWEAPON", None), ("DRUID", 7, "INVTYPE_WEAPON", "sell"),
            ("SHAMAN", 5, "INVTYPE_2HWEAPON", None), ("HUNTER", 2, "INVTYPE_RANGED", None),
            ("MAGE", 15, "INVTYPE_WEAPON", None), ("UNKNOWN", 1, "INVTYPE_2HWEAPON", None),
            ("HUNTER", 50, "INVTYPE_WEAPON", None),
        ]:
            self.check(cls, 2, sub, slot, expected)

    def test_armor_is_checked_in_its_actual_slot_and_ignores_training_level(self):
        for cls, sub, slot, expected in [
            ("ROGUE", 3, "INVTYPE_CHEST", "sell"), ("WARRIOR", 4, "INVTYPE_HEAD", None),
            ("HUNTER", 3, "INVTYPE_CHEST", None), ("DRUID", 2, "INVTYPE_CHEST", None),
            ("WARLOCK", 2, "INVTYPE_HAND", "sell"), ("PRIEST", 3, "INVTYPE_CLOAK", None),
            ("MAGE", 6, "INVTYPE_SHIELD", "sell"), ("SHAMAN", 6, "INVTYPE_SHIELD", None),
            ("ROGUE", 7, "INVTYPE_RELIC", "sell"), ("PALADIN", 7, "INVTYPE_RELIC", None),
            ("DRUID", 8, "INVTYPE_RELIC", None), ("SHAMAN", 9, "INVTYPE_RELIC", None),
            ("ROGUE", 0, "INVTYPE_HOLDABLE", None),
        ]:
            self.check(cls, 4, sub, slot, expected)

    def test_only_permanent_native_restrictions_count_and_cached(self):
        self.lua.execute('lines[2]={type=43,requirementType=5,usable=false,leftColor={r=1,g=.1,b=.1}}')
        self.check("ROGUE", 4, 0, "INVTYPE_FINGER", None)
        self.lua.execute('lines[2]={type=43,args={{field="requirementType",intVal=0},{field="usable",boolVal=false}}}')
        self.assertEqual(self.lua.eval('advice(4,0,"INVTYPE_FINGER",{itemID=45})'), "sell")
        self.assertEqual(self.lua.eval('advice(4,0,"INVTYPE_FINGER",{itemID=45})'), "sell")
        self.assertEqual(self.g.tooltipReads, 2)
        self.lua.execute('lines[2]={leftText="Clases: Paladín",leftColor={r=1,g=0,b=0}}')
        self.assertEqual(self.lua.eval('advice(4,0,"INVTYPE_FINGER",{itemID=46})'), "sell")

    def test_tools_cosmetics_account_gear_bags_and_uncollected_appearances(self):
        for args in ['2,4,"INVTYPE_WEAPON",{itemID=5956}', '2,20,"INVTYPE_2HWEAPON"',
                     '4,5,"INVTYPE_CHEST"', '1,0,"INVTYPE_BAG"', '11,2,"INVTYPE_QUIVER"',
                     '4,4,"INVTYPE_CHEST",{bindType=8}', '4,4,"INVTYPE_CHEST",{quality=7}']:
            self.assertEqual(self.lua.eval('advice('+args+')'), "keep")
        self.lua.execute("""
            C_TransmogCollection={
                GetItemInfo=function() return 21,32 end,
                PlayerHasTransmogItemModifiedAppearance=function() return known end,
                AccountCanCollectSource=function() return true, true end,
                PlayerCanCollectSource=function() return true, false end}
        """)
        self.check("ROGUE", 4, 4, "INVTYPE_CHEST", "keep")
        self.assertEqual(self.lua.eval('advice(4,4,"INVTYPE_CHEST",{bound=true})'), "sell")
        self.g.known = True
        self.check("ROGUE", 4, 4, "INVTYPE_CHEST", "sell")

    def test_plain_soulbound_armor_needs_strict_stat_dominance_without_an_effect(self):
        self.lua.execute("""
            bagStats={RESISTANCE0_NAME=20, ITEM_MOD_STAMINA_SHORT=1}
            eqStats={RESISTANCE0_NAME=30, ITEM_MOD_STAMINA_SHORT=1}
            function GetInventoryItemLink(unit,slot) if slot==5 then return "equipped" end end
            C_Item.GetItemStats=function(link) return link=="equipped" and eqStats or bagStats end
        """)
        check = 'advice(4,2,"INVTYPE_CHEST",{bound=true,quality=1})'
        self.assertEqual(self.lua.eval(check), "sell")
        self.assertIsNone(self.lua.eval(check.replace("quality=1","quality=2")))
        self.lua.execute('bagStats.ITEM_MOD_AGILITY_SHORT=3')
        self.assertIsNone(self.lua.eval(check))
        self.lua.execute('bagStats.ITEM_MOD_AGILITY_SHORT=nil; lines[3]={type=45}')
        self.assertIsNone(self.lua.eval(check.replace("quality=1","quality=1,itemID=19")))
        self.assertIsNone(self.lua.eval('advice(4,2,"INVTYPE_CHEST",{itemLevel=1})'))
