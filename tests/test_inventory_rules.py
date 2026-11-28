"""Inventory suggestions using the actual Lua module and Forever's bag API shapes."""
import unittest

from lupa.luajit21 import LuaRuntime

from test_addon import ADDON


HOST = """
ns = {char = {activeGuide="arathi"}, order={"arathi", "coast"}, guides={}}
slots, details, flags, entries, objectives, specials, delivered, quotes = {}, {}, {}, {}, {}, {}, {}, {}
ns.guides.arathi = {steps={{goals={{quest=23, item=102, t="collect", title="La llave"}}},
    {goals={{quest=67, detourItems={["900118"]=1}, t="turnin", title="La tela"}}}}}
ns.guides.coast = {steps={{goals={{quest=11, item=101, t="collect", title="El pedido"}}}}}
cursor, reads, marketReads = 1, 0, 0
function ns:GetCurrent() return self.guides[self.char.activeGuide], nil, {cursor=cursor} end
function ns:IsQuestDelivered(id) return delivered[id] end
function ns:GetProfessionRank() return 0 end
function ns:GetInventoryDisplayQuote(_, bag, slot) marketReads=marketReads+1; return quotes[slot] end
function time() return 10000 end
function CreateFrame()
    local f = {}
    function f:RegisterEvent() end
    function f:SetScript(_, fn) invalidate = fn end
    return f
end
function GetQuestLogSpecialItemInfo(i) return specials[i] end
C_QuestLog = {
    GetNumQuestLogEntries=function() reads=reads+1; return #entries end,
    GetInfo=function(i) return entries[i] end,
    GetQuestObjectives=function(id) return objectives[id] end,
}
NUM_BAG_SLOTS=1
C_Container = {
    GetContainerNumSlots=function(b) return b == 0 and 12 or 2 end,
    GetContainerItemInfo=function(b, s) return slots[b * 100 + s] end,
    GetContainerItemQuestInfo=function(b, s)
        if flags[s] == "missing" then return end
        return flags[s] or {isQuestItem=false, isActive=false}
    end,
}
C_Item = {GetItemInfo=function(link)
    local id=tonumber(tostring(link):match("item:(%d+)")) or link
    local r=details[id]
    if r then return r.name, link, r.quality, 1, 1, "", "", 20, r.equip or "", 135, r.price, r.class, r.sub, r.bind, 0, nil, r.reagent end
end}
function put(slot,id,price,class,quality,sub)
    local info = {itemID=id, hyperlink="item:"..id, quality=quality or 0, stackCount=3, iconFileID=135,
        isBound=false, isLocked=false, isReadable=false, hasLoot=false}
    slots[slot]=info
    details[id]={name="Objeto "..id, class=class or 15, sub=sub or 0, quality=quality or 0, price=price}
end
function get(slot) return ns.Inventory:GetItem(0,slot) end
"""


class InventoryRuleTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(HOST)
        self.g = self.lua.globals()
        for module in ("InventoryEquipment.lua", "InventoryCraftingMaterials.lua", "InventorySupplies.lua", "InventoryRules.lua"):
            self.lua.execute((ADDON / module).read_text(encoding="utf-8"), "RutaXP", self.g.ns)

    def test_protection_is_per_character_and_applies_to_all_stacks(self):
        self.lua.execute('put(1,100,7);put(2,100,7);put(102,700,7);ns.Inventory:SetProtected(100,true)')
        rows = self.g.ns.Inventory.ListItems(self.g.ns.Inventory)
        self.assertEqual([(r.bag, r.slot, r.vendorPrice, r.count, r.advice) for r in rows.values()],
                         [(0, 1, 7, 3, "keep"), (0, 2, 7, 3, "keep"), (1, 2, 7, 3, "sell")])
        self.lua.execute('first=ns.char; ns.char={}')
        self.assertEqual(self.g.get(1).advice, "sell")
        self.lua.execute('ns.char=first; ns.Inventory:SetProtected(100,false)')
        self.assertEqual(self.g.get(2).advice, "sell")

    def test_guide_and_journal_protection_survive_advancing_and_leaving_the_chapter(self):
        self.lua.execute('put(1,101,10);put(2,102,10);put(3,900118,10)')
        self.assertEqual(self.g.get(1).advice, "sell")
        self.assertIn("La llave", self.g.get(2).reason)
        self.assertIn("La tela", self.g.get(3).reason)
        self.lua.execute('cursor=2; delivered[67]=true')
        self.assertEqual((self.g.get(2).advice, self.g.get(3).advice), ("sell", "sell"))
        self.lua.execute('entries={{questID=11,isHeader=false,title="Encargo pendiente"}}; invalidate()')
        self.assertIn("Encargo pendiente", self.g.get(1).reason)
        self.lua.execute('entries={}; invalidate()')
        self.assertEqual(self.g.get(1).advice, "sell")
        self.assertEqual(self.g.reads, 3)

    def test_reagent_bag_and_available_keyring_without_bank_items(self):
        self.lua.execute("""
            NUM_BAG_SLOTS=4; NUM_TOTAL_BAG_FRAMES=5; KEYRING_CONTAINER=-2
            C_Container.GetContainerNumSlots=function(bag) return 1 end
            C_ActionBar={ShouldShowKeyring=function() return true end}
            put(1,20,1); put(501,21,10,7); put(-199,22,0,13); put(601,23,0); put(-99,24,0)
        """)
        inv = self.g.ns.Inventory
        self.assertEqual([(r.bag, r.category) for r in inv.ListItems(inv).values()],
                         [(0, "junk"), (5, "material"), (-2, "quest")])
        self.lua.execute('C_ActionBar.ShouldShowKeyring=function() return false end')
        self.assertEqual([r.bag for r in inv.ListItems(inv).values()], [0, 5])

    def test_quest_start_special_item_and_localized_objectives_outside_any_guide(self):
        self.lua.execute("""
            put(1,201,2); put(2,202,3); put(3,203,4); put(4,204,5); put(5,205,5)
            flags[1]={isQuestItem=false, questID=887, isActive=false}
            details[202].bind=4; details[204].name="Piel gruesa"
            entries={{isHeader=false,questID=666,title="Fuera de la ruta"}}
            specials[1]="|Hitem:203:0|h[Diario]|h"
            objectives[666]={{type="item",text="Piel gruesa: 5/5",finished=true},
                {type="item",objectID=205,text="Un objeto",finished=false}}
        """)
        self.assertTrue(all(self.g.get(i).advice == "keep" for i in range(1, 6)))
        self.assertTrue(all(self.g.get(i).category == "quest" for i in range(1, 6)))

    def test_grey_quality_alone_is_insufficient_to_recommend_discard(self):
        self.lua.execute("""
            put(1,301,0,7); put(2,302,5,4); put(3,303,0); put(4,304,0); put(5,305,1); put(6,306,0)
            slots[3].hasLoot=true; slots[4].isReadable=true; flags[5]="missing"; details[306]=nil
            put(7,6948,0); put(8,308,0); details[308].reagent=true
            put(9,309,0); slots[9].isLocked=true; put(10,310,0,15,0,2)
        """)
        self.assertTrue(all(self.g.get(i).advice == "review" for i in (1, 2, 3, 4, 5, 6, 8, 9)))
        self.assertEqual(self.g.get(10).advice, "keep")  # companion pet
        self.assertEqual(self.g.get(7).advice, "keep")
        self.assertEqual(self.g.get(6).vendorPrice, None)
        self.assertEqual(self.g.marketReads, 0)
        self.assertIsNone(self.g.get(11))

    def test_mana_only_potions_for_rogue_and_warrior(self):
        self.lua.execute("""
            function UnitClass() return "Clase localizada", classToken end
            for slot, id in ipairs({2455, 3385, 3827, 6149, 13443, 13444, 17351, 17352, 18841,
                                    282013, 287968, 287969}) do
                put(slot, id, 100, 0, 1, 1)
            end
            details[3385].name="Poción de maná inferior"
            details[3385].reagent=true
            put(13, 858, 100, 0, 1, 1)    -- healing
            put(14, 2456, 100, 0, 1, 1)   -- minor rejuvenation: health and mana
            put(15, 999999, 100, 0, 1, 1) -- effect unknown to this client
        """)
        labels = self.g.ns.Inventory.adviceLabels
        for token in ("ROGUE", "WARRIOR"):
            with self.subTest(token=token):
                self.g.classToken = token
                self.assertEqual([labels[self.g.get(slot).advice] for slot in range(1, 16)],
                                 ["Vender"] * 12 + ["Tener"] * 3)

    def test_mana_potion_for_mana_classes_and_unknown_class(self):
        self.lua.execute("""
            put(1, 3385, 100, 0, 1, 1)
            function UnitClass() return "Clase localizada", classToken end
            function UnitPowerType() return 3, "ENERGY" end -- druid in cat form
        """)
        labels = self.g.ns.Inventory.adviceLabels
        for token in ("MAGE", "PALADIN", "DRUID", None):
            with self.subTest(token=token):
                self.g.classToken = token
                self.assertEqual(labels[self.g.get(1).advice], "Tener")

    def test_mana_potion_protections_override_class_advice(self):
        self.lua.execute("""
            function UnitClass() return "Pícaro", "ROGUE" end
            put(1, 2455, 100, 0, 1, 1); ns.Inventory:SetProtected(2455, true)
            put(2, 3385, 100, 0, 1, 1); flags[2]={isQuestItem=true}
            put(3, 3827, 100, 0, 1, 1)
            entries={{isHeader=false,questID=123,title="Entrega la poción"}}
            objectives[123]={{type="item",objectID=3827,finished=false}}
            put(4, 6149, 100, 0, 1, 1)
            ns.guides.arathi.steps[1].goals[1].item=6149
        """)
        self.assertEqual([self.g.get(slot).advice for slot in range(1, 5)], ["keep"] * 4)

    def test_mana_potion_with_missing_price_or_unavailable_journal(self):
        self.lua.execute("""
            function UnitClass() return "Pícaro", "ROGUE" end
            put(1, 3385, nil, 0, 1, 1)
            put(2, 2455, 0, 0, 1, 1)
        """)
        labels = self.g.ns.Inventory.adviceLabels
        self.assertEqual([labels[self.g.get(slot).advice] for slot in (1, 2)], ["Tener", "Tener"])
        self.lua.execute("details[3385].price=100; C_QuestLog.GetNumQuestLogEntries=nil; invalidate()")
        self.assertEqual(labels[self.g.get(1).advice], "Tener")

    def test_market_can_reverse_advice_without_rereading_the_log(self):
        self.lua.execute('put(1,990,2); put(2,991,0)')
        self.assertEqual((self.g.get(1).advice, self.g.get(2).advice), ("sell", "review"))
        self.lua.execute('quotes[1]={seenAt=9999,unitPrice=80,hasListings=true};quotes[2]={seenAt=9999,hasListings=false}')
        self.assertEqual((self.g.get(1).advice, self.g.get(2).advice), ("sell", "discard"))
        self.lua.execute('quotes[2].hasListings=true')
        self.assertEqual(self.g.get(2).advice, "review")  # bid only
        self.lua.execute('quotes[2]={seenAt=8100,hasListings=false}')
        self.assertEqual(self.g.get(2).advice, "review")  # stale
        self.lua.execute('quotes[1].reference=true; quotes[2]={reference=true,seenAt=9999,hasListings=false}')
        self.assertIn("subasta", self.g.get(1).reason)
        self.assertEqual(self.g.get(2).advice, "review")
        self.lua.execute('slots[2].isBound=true')
        self.assertEqual(self.g.get(2).advice, "discard")
        self.assertEqual(self.g.reads, 1)

    def test_compact_actions_keep_quest_items_and_objects_with_uncertain_value(self):
        self.lua.execute("""
            put(1,102,9); put(2,307,0); put(3,308,3); put(4,309,0)
            slots[4].isBound=true
        """)
        labels = self.g.ns.Inventory.adviceLabels
        self.assertEqual([labels[self.g.get(i).advice] for i in range(1, 5)],
                         ["Tener", "Tener", "Vender", "Tirar"])

    def test_whole_bag_and_hover_follow_the_same_personal_advice(self):
        self.lua.execute("""
            function UnitClass() return "Clase", token end
            put(1,3385,30,0,1,1); put(2,50002,150,4,2,4)
            put(3,50003,0,15,0); slots[3].isBound=true
            put(4,50004,20,15,1,5); put(101,50005,160,4,2,4)
            for _, id in ipairs({50002,50005}) do details[id].equip="INVTYPE_CHEST" end
            entries={{isHeader=false,questID=444,title="Entrega de armaduras"}}
            objectives[444]={{type="item",objectID=50005,finished=true}}
        """)
        inventory = self.g.ns.Inventory
        for token, expected in (("ROGUE", ["Vender", "Vender", "Tirar", "Tener", "Tener"]),
                                ("PALADIN", ["Tener", "Tener", "Tirar", "Tener", "Tener"])):
            with self.subTest(token=token):
                self.g.token = token
                rows = list(inventory.ListItems(inventory).values())
                self.assertEqual([inventory.adviceLabels[row.advice] for row in rows], expected)
                for row in rows:
                    hovered = inventory.GetItem(inventory, row.bag, row.slot)
                    self.assertEqual((row.advice, row.reason), (hovered.advice, hovered.reason))

    def test_market_only_sale_needs_a_tradeable_item_and_a_matching_quote(self):
        self.lua.execute("""
            function UnitClass() return "Pícaro", "ROGUE" end
            put(1,3385,0,0,1,1)
            quotes[1]={unitPrice=30,reference=true}
        """)
        self.assertEqual(self.g.get(1).advice, "sell")
        self.lua.execute("quotes[1].baseReference=true")
        self.assertEqual(self.g.get(1).advice, "review")
        self.lua.execute("quotes[1].baseReference=false;slots[1].isBound=true")
        self.assertEqual(self.g.get(1).advice, "review")

    def test_missing_journal_and_unrecognized_or_secret_item_data_fail_closed(self):
        self.lua.execute("""
            put(1,333,0);slots[1].isBound=true; C_QuestLog.GetNumQuestLogEntries=nil
            slots[2]={iconFileID=13}
        """)
        self.assertEqual(self.g.get(1).advice, "review")
        row = self.g.get(2)
        self.assertEqual((row.advice, row.itemID, row.vendorPrice), ("review", None, None))
        self.lua.execute("""
            C_QuestLog.GetNumQuestLogEntries=function() return 0 end; invalidate()
            function issecretvalue(v) return v == "PRIVATE" end
            flags[1]={isQuestItem="PRIVATE"}; slots[1].isLocked="PRIVATE"
        """)
        self.assertEqual(self.g.get(1).advice, "review")

    def test_legacy_bag_and_item_shape_uses_same_advice_and_price(self):
        self.lua.execute("""
            C_Container=nil; GetItemInfo=C_Item.GetItemInfo; C_Item=nil; put(3,611,20)
            function GetContainerNumSlots(b) return b==0 and 3 or 0 end
            function GetContainerItemInfo(b,s)
                if s==3 then return 135, 3, false, 0, false, false, "item:611", false, false, 611, false end
            end
            function GetContainerItemQuestInfo(b,s) return false, nil, false end
        """)
        rows = self.g.ns.Inventory.ListItems(self.g.ns.Inventory)
        self.assertEqual((rows[1].itemID, rows[1].advice, rows[1].vendorPrice), (611, "sell", 20))
