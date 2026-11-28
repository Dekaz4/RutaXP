"""Class and profession decisions against the Forever crafting relations."""
import unittest

from lupa.luajit21 import LuaRuntime

from test_addon import ADDON


class InventorySupplyTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            ns, ranks = {}, {}
            token = "ROGUE"
            function UnitClass() return "localized class", token end
            function ns:GetProfessionRank(id) return ranks[id] or 0 end
            item = {bag=0, slot=2, classID=0, subclassID=1}
            function check(id, group, sub)
                item.itemID=id; item.classID=group; item.subclassID=sub
                return ns.InventorySuppliesAdvice(item)
            end
        """)
        self.g = self.lua.globals()
        for module in ("InventoryCraftingMaterials", "InventorySupplies"):
            self.lua.execute((ADDON / (module + ".lua")).read_text(encoding="utf-8"), "RutaXP", self.g.ns)

    def check(self, item, group=0, sub=1):
        result = self.g.check(item, group, sub)
        return result[0] if result else None

    def test_resource_rules_for_forever_classes(self):
        for token, mana, rage, tea in [
            ("ROGUE", "sell", "sell", "keep"), ("WARRIOR", "sell", "keep", "sell"),
            ("DRUID", "keep", "keep", "keep"), ("PALADIN", "keep", "sell", "sell"),
            ("HUNTER", "keep", "sell", "sell"),
        ]:
            with self.subTest(token=token):
                self.g.token = token
                self.assertEqual([self.check(id) for id in (3385, 287969, 5631, 7676, 858, 2456, 20002)],
                                 [mana, mana, rage, tea, "keep", "keep", "keep"])

    def test_water_and_mana_can_be_required_by_own_profession(self):
        self.assertEqual(self.check(1179, 0, 5), "sell")
        self.g.ranks[185] = 1
        self.assertEqual(self.check(1179, 0, 5), "keep")
        self.assertEqual(self.check(3385), "sell")
        self.g.ranks[165] = 10
        self.assertIn("Peletería", self.g.check(3385, 0, 1)[1])

    def test_poisons_ammo_and_class_reagents(self):
        for token, poison, ammo, symbol, rune in [
            ("ROGUE", "keep", "keep", "sell", "sell"),
            ("PALADIN", "sell", "sell", "keep", "sell"),
            ("HUNTER", "sell", "keep", "sell", "sell"),
            ("MAGE", "sell", "sell", "sell", "keep"),
        ]:
            with self.subTest(token=token):
                self.g.token = token
                self.assertEqual([self.check(6947), self.check(2512, 6, 2), self.check(21177, 5, 0),
                                  self.check(17032, 5, 0)], [poison, ammo, symbol, rune])

    def test_materials_all_recipes_and_profession_changes(self):
        self.assertEqual(self.check(2589, 7, 5), "sell")
        for skill in (129, 164, 197, 202):
            self.g.ranks[skill] = 1
            self.assertEqual(self.check(2589, 7, 5), "keep")
            self.g.ranks[skill] = None
        self.assertEqual(self.check(2770, 7, 7), "sell")
        self.g.ranks[186] = 1
        self.assertEqual(self.check(2770, 7, 7), "keep")
        self.g.ranks[186] = None
        self.assertIsNone(self.check(999999, 7, 7))
        self.assertIsNone(self.check(2770, 7, 2))  # dual-use explosive/device would be ineligible for raw sale

    def test_recipe_status_uses_character_and_native_translated_marker(self):
        self.lua.execute("""
            ITEM_SPELL_KNOWN="Ya conocido"
            C_TooltipInfo={GetBagItem=function(b,s)
                assert(b==0 and s==2)
                return {lines={{leftText=knownLine}}}
            end}
        """)
        self.assertEqual(self.check(2406, 9, 1), "sell")
        self.g.ranks[165] = 1
        self.assertEqual(self.check(2406, 9, 1), "keep")
        self.g.knownLine = "Ya conocido"
        self.assertEqual(self.check(2406, 9, 1), "sell")

    def test_unreadable_api_unknown_classes_and_unknown_food(self):
        self.g.token = "NEW_CLASS"
        self.assertIsNone(self.check(5631))
        self.assertEqual(self.check(999999, 0, 5), "review")
        self.lua.execute("function ns:GetProfessionRank() return nil end")
        self.assertEqual(self.check(3385), "review")
        self.assertEqual(self.check(2770, 7, 7), "review")
        self.assertIsNone(self.check(2406, 9, 1))

    def test_first_aid_restricted_bandages(self):
        self.assertEqual(self.check(14530, 0, 7), "sell")
        self.g.ranks[129] = 1
        self.assertEqual(self.check(14530, 0, 7), "keep")
