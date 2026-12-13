import unittest
from pathlib import Path

from lupa.luajit21 import LuaRuntime


class InventoryTooltipTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            reads = 0
            lookups = 0
            ns = {char = {}, Inventory = {adviceLabels = {keep="Tener", discard="Tirar", sell="Vender"}}}
            local advice = {[1]="sell", [3]="keep", [4]="discard"}
            coins = "27|TInterface\\\\MoneyFrame\\\\UI-CopperIcon:0|t"
            function ns.Inventory:GetItem(bag, slot)
                reads = reads + 1
                if slot == 2 then return nil end
                return {bag=bag, slot=slot, bound=(slot==3), advice=advice[slot], reason="Encargo activo"}
            end
            function ns:GetInventoryCompactPrice(item)
                assert(item.bag==0)
                lookups = lookups + 1
                if item.slot == 1 then return coins end
            end
            function ns:RequestInventoryMarketQuote() error("search on hover") end
            NUM_TOTAL_BAG_FRAMES = 5
            GameTooltip = {SetBagItem=function() end, lines={}}
            function GameTooltip:IsForbidden() return self.forbidden end
            function GameTooltip:IsShown() return not self.hidden end
            function GameTooltip:Show() self.hidden = false end
            function GameTooltip:AddLine(text) table.insert(self.lines, text) end
            function hooksecurefunc(owner, method, hook)
                assert(method=="SetBagItem" and not owner.hook)
                owner.hook = hook
            end
        """)
        source = Path(__file__).resolve().parents[1] / "RutaXP" / "InventoryTooltip.lua"
        self.lua.execute(source.read_text(encoding="utf8"), "RutaXP", self.lua.globals().ns)

    def test_reads_only_hovered_slot_and_uses_cached_price(self):
        self.lua.execute('GameTooltip:AddLine("Objeto de WoW"); GameTooltip:hook(0, 1)')
        g = self.lua.globals()
        self.assertEqual((g.reads, g.lookups), (1, 1))
        self.assertEqual(list(g.GameTooltip.lines.values()),
                         ["Objeto de WoW", "Vender  " + g.coins])

    def test_hidden_forbidden_bank_and_preference_off_do_not_read(self):
        self.lua.execute("""
            GameTooltip.forbidden=true; GameTooltip:hook(0,1)
            GameTooltip.forbidden=false; GameTooltip.hidden=true; GameTooltip:hook(0,1)
            GameTooltip.hidden=false; GameTooltip:hook(6,1); GameTooltip:hook(-1,1)
            ns.char.inventory = {showBagTooltip=false}; GameTooltip:hook(0,1)
        """)
        self.assertEqual(self.lua.globals().reads, 0)
        self.assertEqual(self.lua.globals().lookups, 0)

    def test_only_uncertain_recommendations_have_a_question_mark(self):
        self.lua.execute("""
            ns:AddInventoryCompactLine(GameTooltip, {advice='review',bag=0,slot=3})
            ns:AddInventoryCompactLine(GameTooltip, {advice='keep',bag=0,slot=3})
        """)
        self.assertIn('?', self.lua.globals().GameTooltip.lines[1])
        self.assertEqual('Tener', self.lua.globals().GameTooltip.lines[2])

    def test_empty_slot_and_items_without_valuation(self):
        self.lua.execute("for slot=2,5 do GameTooltip:hook(0,slot) end")
        g = self.lua.globals()
        self.assertEqual((g.reads, g.lookups), (4, 3))
        self.assertEqual(list(g.GameTooltip.lines.values()), ["Tener", "Tirar", "Tener"])
