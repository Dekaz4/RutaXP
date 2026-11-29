"""Exercise the bag recommendation against mixed Forever quest logs."""
import unittest

from lupa.luajit21 import LuaRuntime

from test_addon import ADDON
from test_inventory_rules import HOST


class InventoryQuestProtectionTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(HOST)
        self.g = self.lua.globals()
        for module in ("InventoryEquipment.lua", "InventoryCraftingMaterials.lua", "InventorySupplies.lua", "InventoryRules.lua"):
            self.lua.execute((ADDON / module).read_text(encoding="utf8"), "RutaXP", self.g.ns)

    def test_gorilla_fangs_follow_fins_active_quest_until_the_heart_is_looted(self):
        self.lua.execute("""
            feverGuide = "forever/alliance/40-50/01-stranglethorn-vale"
            function ns:RegisterGuide(guide)
                if guide.id == feverGuide then
                    self.guides[guide.id] = guide
                    table.insert(self.order, guide.id)
                end
            end
            entries = {{isHeader=false, questID=348, title="La fiebre de Tuercespina"}}
            objectives[348] = {{type="item", itemID=2797, text="Corazón de Mokk: 0/1"}}
            delivered[349] = true
            C_Item.GetItemCount = function(id, bank)
                assert(id==2797 and bank==false)
                return heart or 0
            end
            C_QuestLog.IsComplete = function(id) return id == 348 and ready or false end
            put(1,2799,5)
        """)
        self.lua.execute((ADDON / "Leveling.lua").read_text(encoding="utf8"), "RutaXP", self.g.ns)
        for guide, cursor in ((self.g.feverGuide, 26), ("coast", 2)):
            with self.subTest(guide=guide):
                self.g.ns.char.activeGuide, self.g.cursor = guide, cursor
                self.g.heart, self.g.ready = 0, False
                self.assertEqual(self.g.get(1).advice, "keep")
                self.assertIn("La fiebre de Tuercespina", self.g.get(1).reason)
                self.g.heart = 1  # No quest event has fired since looting.
                self.assertEqual(self.g.get(1).advice, "sell")
                self.g.heart, self.g.ready = 0, True
                self.assertEqual(self.g.get(1).advice, "sell")

    def test_optional_event_on_clients_without_it(self):
        self.lua.execute("""
            local makeFrame = CreateFrame
            CreateFrame = function(...)
                local f = makeFrame(...)
                function f:RegisterEvent(event)
                    if event=="QUEST_DATA_LOAD_RESULT" then error("Unknown event") end
                end
                return f
            end
        """)
        self.lua.execute((ADDON / "InventoryRules.lua").read_text(encoding="utf8"), "RutaXP", self.g.ns)
        self.lua.execute("put(1,9999,8)")
        self.assertEqual(self.g.get(1).advice, "sell")

    def test_collapsed_header_talk_delivery_and_unrelated_loot(self):
        self.lua.execute("""
            entries = {
                {isHeader=true, isCollapsed=true},
                {isHeader=false, questID=800, title="Habla con Phin"},
                {isHeader=false, questID=801, title="Entrega al intendente"},
                {isHeader=false, questID=802, title="Ayuda interna", isHidden=true},
            }
            C_QuestLog.GetNumQuestLogEntries = function() reads=reads+1; return 4, 2 end
            C_QuestLog.GetNumQuestObjectives = function(id) return ({[800]=0,[801]=3})[id] end
            objectives[801] = {
                {type="item", text="|cff00ff00Piel gruesa|r: 5/5", finished=true},
                {type="item", text="  1/3   Paño de lino  "},
                {type="item", text="|Hitem:3385:0|h[Poción de maná inferior]|h (1/1)", finished=true}
            }
            put(1,5001,5); put(2,5001,5); details[5001].name="Piel gruesa"
            put(3,5002,5); details[5002].name="Paño de lino"
            put(4,3385,30,0,1,1); put(5,287969,30,0,1,1)
            details[3385].name="Poción de maná inferior"; details[287969].name=details[3385].name
            function UnitClass() return "Pícaro","ROGUE" end
            put(6,5004,10)
        """)
        self.assertTrue(all("Entrega al intendente" in self.g.get(i).reason for i in (1, 2, 3, 4)))
        self.assertEqual(self.g.get(5).category, "consumable")
        self.assertEqual(self.g.get(6).advice, "sell")
        self.assertEqual(self.g.reads, 1)

    def test_missing_objective_falls_back_without_selecting_a_quest(self):
        self.lua.execute("""
            entries={{isHeader=false,questID=900,title="Un pedido"}}
            objectives[900]={{type="monster",text="Lobo"}}
            C_QuestLog.GetNumQuestObjectives=function(id) assert(id==900); return 2 end
            GetQuestLogLeaderBoard=function(i, index)
                assert(i==2 and index==1)
                return "Piel gruesa (5/5)", "item", true
            end
            put(1,5001,5); details[5001].name="Piel gruesa"; put(2,5002,1)
        """)
        self.assertIn("Un pedido", self.g.get(1).reason)
        self.assertEqual(self.g.get(2).advice, "sell")

    def test_missing_player_entry_or_unreadable_item_defers_until_event(self):
        self.lua.execute("""
            entries={{isHeader=true,isCollapsed=true},{isHeader=false,questID=555,title="Pedido"}}
            C_QuestLog.GetNumQuestLogEntries=function() return #entries, 2 end
            C_QuestLog.GetNumQuestObjectives=function(id) return id==555 and 1 or 0 end
            objectives[555]={{type="item",text="1/3"}}
            put(1,9999,8); put(2,5001,5); details[5001].name="Paño de lino"
        """)
        self.assertEqual(self.g.get(1).advice, "review")
        self.lua.execute('entries[3]={isHeader=false,questID=556,title="Informe"}; invalidate()')
        self.assertEqual(self.g.get(1).advice, "review")
        self.lua.execute('objectives[555][1].text="Paño de lino: 1/3"; invalidate(nil,"QUEST_DATA_LOAD_RESULT")')
        self.assertEqual(self.g.get(1).advice, "sell")
        self.assertIn("Pedido", self.g.get(2).reason)

    def test_collapsed_rows_recovered_by_id_without_opening_headers(self):
        self.lua.execute("""
            entries={{isHeader=true,isCollapsed=true},{isHeader=false,questID=555,title="Encargo previo"}}
            specials[2]="|Hitem:5010:0|h[Herramienta]|h"
            active={[555]=true}
            C_QuestLog.GetNumQuestLogEntries=function()
                reads=reads+1
                return #entries, expected or 1
            end
            C_QuestLog.IsOnQuest=function(id) return active[id] or false end
            C_QuestLog.GetNumQuestObjectives=function(id) return #(objectives[id] or {}) end
            put(1,5010,5); put(2,6001,8); put(3,6002,8); put(4,6003,8); put(5,6004,8)
        """)
        self.assertIn("Encargo previo", self.g.get(1).reason)
        self.lua.execute("""
            entries[2]=nil; expected=4; active[222]=true; active[333]=true; active[23]=true
            C_QuestLog.GetNumQuestWatches=function() return 1 end
            C_QuestLog.GetQuestIDForQuestWatchIndex=function() return 222 end
            C_Map={GetBestMapForUnit=function() return 1417 end}
            C_QuestLog.GetQuestsOnMap=function(map) return {{questID=333},{questID=444}} end
            objectives[222]={{type="item",objectID=6001}}
            objectives[333]={{type="item",objectID=6002}}
            objectives[23]={{type="item",objectID=6003}}
            invalidate()
        """)
        self.assertEqual([self.g.get(i).advice for i in range(1, 6)], ["keep"] * 4 + ["sell"])
        self.lua.execute("active[555]=false; expected=3; invalidate()")
        self.assertEqual(self.g.get(1).advice, "sell")
