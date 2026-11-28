"""Exercise Forever market selection and the documented read-only AHledger/auxForever contracts."""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime


MODULE = Path(__file__).resolve().parents[1] / "RutaXP" / "InventoryProviders.lua"


class InventoryProviderTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            ns = {}
            WOW_PROJECT_ID = 18
            faction, region = "Alliance", "EU"
            function UnitFactionGroup() return faction end
            function GetCurrentRegionName() return region end
            Enum = {GameRule={RPRuleset=11,PvPRuleset=12,HardcoreRuleset=13}}
            active = {}
            C_GameRules = {IsGameRuleActive=function(id) return active[id] == true end}
            function GetServerTime() return 1700000100 end
            function GetItemInfo(id) if id == 2589 then return "Paño" else return "Bastón" end end
            function ledger()
                ledger_calls = 0
                AHledgerAPI = {GetPrice=function(id, market)
                    ledger_calls = ledger_calls + 1
                    requestedMarket = market
                    return {itemID=otherID or id, market=otherMarket or market, median=amount or 300,
                        updated=stamp or 1700000000, snapshot=true}
                end}
            end
            function aux()
                AuxForeverAPI = {IsReady=function() return true end, GetLatestPrice=function(value)
                    lastAuxArg = value
                    return 784, age
                end}
            end
            age = 0
            link = "|Hitem:4575::::::|h[Bastón del Lobo]|h"
            key = { itemID = 4575 }
            baseLink = "|Hitem:2589::::::|h[Paño]|h"
            function read() return ns:GetInventoryProviderQuote(baseLink, {itemID=2589}, faction) end
        """)
        self.lua.execute(MODULE.read_text(encoding="utf-8"), "RutaXP", self.lua.globals().ns)

    def test_exact_economy_and_unavailable_flags(self):
        self.assertEqual(self.lua.eval("ns:GetInventoryForeverMarket()"), ("eu", "normal", "alliance"))
        self.lua.execute("faction='Horde'; region=nil; C_CVar={GetCVar=function() return 'US' end}; active[11]=true")
        for flags, ruleset in [("", "rp"), ("active[12]=true", "rppvp"), ("active[11]=false", "pvp"),
                               ("active[13]=true", "hardcore")]:
            self.lua.execute(flags)
            self.assertEqual(self.lua.eval("ns:GetInventoryForeverMarket()"), ("us", ruleset, "horde"))
        self.lua.execute("Enum.GameRule.PvPRuleset=nil")
        self.assertIsNone(self.lua.eval("ns:GetInventoryForeverMarket()"))

    def test_asian_markets_are_separate_and_numeric_fallback(self):
        self.lua.execute("region='KR'; function GetCurrentRegion() return 1 end")
        self.assertEqual(self.lua.eval("ns:GetInventoryForeverMarket()")[0], "kr")
        self.lua.execute("region=nil; function GetCurrentRegion() return 5 end")
        self.assertEqual(self.lua.eval("ns:GetInventoryForeverMarket()")[0], "cn")

    def test_no_false_normal_region_faction_or_client(self):
        for assignment in ("C_GameRules=nil", "C_GameRules.IsGameRuleActive=function() error('unready') end",
                           "C_GameRules.IsGameRuleActive=function() end", "region='XX'", "faction=nil",
                           "faction='Neutral'", "WOW_PROJECT_ID=1"):
            with self.subTest(assignment=assignment):
                self.setUp()
                self.lua.execute(assignment)
                self.assertIsNone(self.lua.eval("ns:GetInventoryForeverMarket()"))

    def test_ledger_median_per_unit_and_attribution_leave_player_settings_alone(self):
        self.lua.execute("""
            ledger(); active[12]=true
            AHledgerAPI.GetMarket=function() return "forever/normal/horde/us" end
            q=read()
            assert(q.unitPrice==300 and q.reference and q.kind=="median" and q.snapshot)
            assert(q.seenAt==1700000000 and q.ageDays==nil and q.hasListings==nil)
            assert(q.credit=="Prices from AHledger (ahledger.com)")
            assert(q.market=="forever/pvp/alliance/eu" and requestedMarket==q.market)
            assert(not ns:GetInventoryProviderQuote(2589,nil,"Neutral"))
            assert(not ns:GetInventoryProviderQuote(2589,nil,"Horde")); assert(ledger_calls==1)
        """)

    def test_unknown_corrupt_and_incompatible_sources(self):
        self.assertIsNone(self.lua.eval("read()"))
        for assignment in ("otherMarket='forever/rp/horde/us'", "otherID=3", "stamp=0", "stamp=1810000100",
                           "amount=-1", "amount=math.huge", "AHledgerAPI.GetPrice=function() error('no data') end"):
            with self.subTest(assignment=assignment):
                self.setUp()
                self.lua.execute("ledger(); " + assignment)
                self.assertIsNone(self.lua.eval("read()"))
        self.lua.execute("AHledgerAPI=nil; aux(); age=-1")
        self.assertIsNone(self.lua.eval("read()"))
        self.lua.execute("AuxForeverAPI.IsReady=function() return false end; age=0")
        self.assertIsNone(self.lua.eval("read()"))

    def test_variants_missing_or_unpublished_on_aggregated_market(self):
        self.lua.execute("""
            ledger(); aux()
            assert(ns:IsInventoryBaseMarketItem(baseLink,{itemID=2589}))
            assert(not ns:IsInventoryBaseMarketItem(link,key))
            assert(not ns:IsInventoryBaseMarketItem("item:4575::::::-9",key))
            assert(not ns:IsInventoryBaseMarketItem(4575,{itemID=4575,itemSuffix=2}))
            assert(not ns:IsInventoryBaseMarketItem("item:4575",{itemID=4575,battlePetSpeciesID=1}))
            assert(not ns:IsInventoryBaseMarketItem(baseLink,key))
            q=ns:GetInventoryProviderQuote(link,key,"Alliance")
            assert(q.unitPrice==784 and q.kind=="estimate" and q.source=="auxForever")
            assert(q.ageDays==0 and q.seenAt==nil and not q.baseOnly and not q.hasListings)
            assert(lastAuxArg==link and ledger_calls==0)
            function GetItemInfo() end
            key.itemSuffix=17
            assert(not ns:GetInventoryProviderQuote(link,key,"Alliance"))
            assert(not ns:GetInventoryProviderQuote(4575,key,"Alliance"))
            assert(not ns:GetInventoryProviderQuote("item:4575::::::17",key,"Alliance"))
            assert(ledger_calls==0)
        """)
