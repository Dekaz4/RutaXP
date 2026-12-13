"""Replay Forever auction-house replies against the organizer's shipping price reader."""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime


MODULE = Path(__file__).resolve().parents[1] / "RutaXP" / "InventoryMarket.lua"


class InventoryMarketTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            ns = {db={}, char={},worldMapServiceData={ [1434]={{"auctioneer","AH",28,75,"Graves",nil,nil,true,15677}} }}
            row = {itemID=423, link="|Hitem:423::::::-7|h[Espada]|h",bag=0,slot=1}
            seconds, realm, faction, link = 3300, "Maduro", "Alliance", row.link
            key = { itemID=423, itemSuffix=-7, itemLevel=28 }
            commodity, ready, full = false, true, true
            results, timers = {}, {}
            calls, pages = 0, 0
            function GetTime() return seconds end
            function GetServerTime() return 1700000000 + seconds end
            function GetNormalizedRealmName() return realm end
            function GetCurrentRegion() return 3 end
            function UnitExists(u) return u=="npc" end
            function UnitGUID() return "Creature-0-1-0-0-"..tostring(npcID or 0).."-001" end
            function UnitFactionGroup(u) if u=="player" then return "Alliance" end return faction end
            function CreateFrame() return {
                RegisterEvent = function() end,
                SetScript = function(_, _, cb) event = function(e, arg) cb(nil,e,arg) end end,
            } end
            ItemLocation = { CreateFromBagAndSlot=function(_,bag,slot) return {bag=bag,slot=slot} end }
            C_Item = { DoesItemExist=function() return true end, GetItemLink=function() return link end }
            C_Timer = { After=function(_,callback) table.insert(timers,callback) end }
            Enum = { AuctionHouseSortOrder={Price=0}, ItemCommodityStatus={Commodity=2,Item=1,Unknown=0} }
            C_AuctionHouse = {
                GetItemKeyFromItem=function() return key end,
                GetItemCommodityStatus=function() return commodity and 2 or 1 end,
                IsThrottledMessageSystemReady=function() return ready end,
                SendSearchQuery=function(k) calls=calls+1; sentKey=k end,
                HasFullCommoditySearchResults=function() return full end,
                HasFullItemSearchResults=function() return full end,
                RequestMoreItemSearchResults=function() pages=pages+1 end,
                RequestMoreCommoditySearchResults=function() pages=pages+1 end,
                GetNumItemSearchResults=function() return #results end,
                GetNumCommoditySearchResults=function() return #results end,
                GetCommoditySearchResultInfo=function(_,i) return results[i] end,
                GetItemSearchResultInfo=function(_,i) return results[i] end,
            }
            function open() event('AUCTION_HOUSE_SHOW') end
            function close() event('AUCTION_HOUSE_CLOSED') end
            function request() return ns:RequestInventoryMarketQuote(row) end
            function quote() return ns:GetInventoryMarketQuote(row) end
            function text() return ns:GetInventoryMarketText(row) end
        """)
        self.lua.execute(MODULE.read_text(encoding="utf-8"), "RutaXP", self.lua.globals().ns)

    def test_requires_auctioneer_single_click_and_precise_variant(self):
        self.assertFalse(self.lua.eval("request()")[0])
        self.lua.execute("open(); ready=false")
        self.assertFalse(self.lua.eval("request()")[0])
        self.lua.execute("ready=true; assert(request()); assert(not request())")
        self.assertEqual(self.lua.eval("calls"), 1)
        self.lua.execute("""
            results={{buyoutAmount=125,quantity=6},{buyoutAmount=500,quantity=1},{bidAmount=40,quantity=1}}
            event('ITEM_SEARCH_RESULTS_UPDATED', {itemID=423,itemLevel=28,itemSuffix=8})
            event('COMMODITY_SEARCH_RESULTS_UPDATED', 423)
            assert(not quote())
            event('ITEM_SEARCH_RESULTS_UPDATED', key)
        """)
        self.assertEqual(self.lua.eval("quote().unitPrice"), 125)
        self.assertEqual(self.lua.eval("ns:GetInventoryMarketQuote(row.link).unitPrice"), 125)
        self.lua.execute("key.itemSuffix=12")
        self.assertIsNone(self.lua.eval("quote()"))

    def test_hover_outdoors_on_first_login_reads_published_prices_only(self):
        self.lua.execute("""
            function ns:GetInventoryForeverMarket() return 'eu', 'normal', 'alliance' end
            function ns:IsInventoryBaseMarketItem(value, k) return k.itemSuffix == 0 end
            local ts = GetServerTime() - 3600
            RutaXPMarketData = { ['eu:normal:alliance'] = {ts=ts, prices={[423]=188}},
                ['eu:pvp:alliance'] = {ts=ts, prices={[423]=999}} }
            key.itemSuffix=0; row.link='|Hitem:423|h[Material]|h'; link=row.link
            assert(text():find('Mercado aprox.') and text():find('Umbral Market') and text():find('hace 1 h'))
            assert(ns:GetInventoryDisplayQuote(row).unitPrice==188 and not quote() and calls==0)
            key.itemSuffix=-7; assert(text():find('objeto base'))
            link='|Hitem:999|h[Movido]|h'; assert(not ns:GetInventoryDisplayQuote(row))
            link=row.link; seconds=seconds-7200; assert(not ns:GetInventoryDisplayQuote(row))
        """)

    def test_stale_reference_yields_to_fresh_quote_and_credit_stays_in_details(self):
        self.lua.execute("""
            function ns:GetInventoryForeverMarket() return 'eu','normal','alliance' end
            function ns:IsInventoryBaseMarketItem() return true end
            key.itemSuffix=0; row.link='|Hitem:423|h[Material]|h'; link=row.link
            published={ts=GetServerTime()-30*86400,prices={[423]=188}}
            RutaXPMarketData={['eu:normal:alliance']=published}
            assert(ns:GetInventoryCompactPrice(row):find('~1,88',1,true))
            provider={unitPrice=500,seenAt=GetServerTime()-180,source='fresh',house='Alliance',reference=true}
            function ns:GetInventoryProviderQuote() return provider end
            assert(ns:GetInventoryDisplayQuote(row)==provider)
            assert(ns:GetInventoryCompactPrice(row):find('5 |T',1,true))
            provider.credit='source attribution'
            assert(text():find('source attribution',1,true))
            assert(ns:GetInventoryCompactPrice(row):find('~1,88',1,true))
            published.ts=GetServerTime()-50
            assert(ns:GetInventoryDisplayQuote(row).source=='Umbral Market' and calls==0)
        """)

    def test_variant_and_direct_quote_remain_separate_from_other_houses(self):
        self.lua.execute("""
            function ns:GetInventoryForeverMarket() return 'eu','normal','alliance' end
            function ns:IsInventoryBaseMarketItem() return false end
            local data = {ts=GetServerTime()-5,prices={[423]=7},variants={[423]={['12718']=85}}}
            RutaXPMarketData={['eu:normal:alliance']=data}
            row.link='|Hitem:423:0:0:0:0:0:0:0:0:0:0:0:1:12718|h[Espada del águila]|h'; link=row.link
            assert(ns:GetInventoryDisplayQuote(row).unitPrice==85 and not text():find('objeto base'))
            open(); assert(request()); results={{buyoutAmount=140}}
            event('ITEM_SEARCH_RESULTS_UPDATED',key)
            assert(ns:GetInventoryDisplayQuote(row).source=='auction')
            close(); npcID=15677; open(); assert(not ns:GetInventoryDisplayQuote(row))
            close(); assert(ns:GetInventoryDisplayQuote(row).source=='auction')
        """)

    def test_compact_bag_price_is_per_unit_and_uses_one_coin(self):
        self.lua.execute("""
            row.count = 18
            function ns:GetInventoryDisplayQuote(item)
                assert(item == row)
                return {unitPrice=price}
            end
            function compact() return ns:GetInventoryCompactPrice(row) end
        """)
        for price, label, icon in [(5, "5", "Copper"), (100, "1", "Silver"),
                                  (321, "3,21", "Silver"), (10000, "1", "Gold"),
                                  (125023, "12,5", "Gold")]:
            self.lua.globals().price = price
            self.assertEqual(self.lua.eval("compact()"), f"{label} |TInterface\\MoneyFrame\\UI-{icon}Icon:12:12|t")
        self.lua.execute("price=nil; assert(not compact()); row.quote={unitPrice=23}")
        self.lua.execute("""
            assert(compact():find('CopperIcon')); row.quote.baseReference=true; assert(not compact())
            row.quote.baseReference=false; row.quote.credit='Attribution'; assert(not compact())
            row.bound=true; assert(not compact())
        """)

    def test_last_snapshot_is_scoped_and_never_refreshed_by_reading(self):
        self.lua.execute("""
            open(); assert(request()); results={{buyoutAmount=360,quantity=3}}
            event('ITEM_SEARCH_RESULTS_UPDATED',key); close(); seconds=seconds+3600
            assert(quote().house=='Alliance'); assert(quote().unitPrice==360)
        """)
        self.assertIn("hace 1 h", self.lua.eval("text()"))
        self.lua.execute("realm='Nazario'; assert(not quote()); realm='Maduro'; faction=nil; open(); assert(not quote())")
        self.assertEqual(self.lua.eval("ns:GetInventoryMarketScanState()"), "unknown-house")
        self.lua.execute("npcID=15677")
        self.lua.execute("assert(request()); results={}; event('ITEM_SEARCH_RESULTS_UPDATED',key); close()")
        self.assertEqual(self.lua.eval("quote().house"), "Neutral")
        self.assertIsNone(self.lua.eval("quote().unitPrice"))
        self.assertIn("Sin ofertas", self.lua.eval("text()"))
        self.lua.execute("npcID=nil; faction='Horde'; open(); assert(not quote()); close(); faction='Alliance'; open()")
        self.assertEqual(self.lua.eval("quote().unitPrice"), 360)
        self.assertEqual(self.lua.eval("calls"), 2)

    def test_paginated_commodities_store_unit_price_only_after_full_reply(self):
        self.lua.execute("""
            commodity=true; key={itemID=423}; open(); assert(request()); full=false
            results={{quantity=20,unitPrice=200}}
            event('COMMODITY_SEARCH_RESULTS_UPDATED',423); event('COMMODITY_SEARCH_RESULTS_ADDED',423)
            assert(not quote()); assert(pages==1)
            results[2]={quantity=50,unitPrice=125}; full=true
            event('COMMODITY_SEARCH_RESULTS_ADDED',423)
        """)
        self.assertEqual(self.lua.eval("quote().unitPrice"), 125)
        self.assertEqual(self.lua.eval("ns:GetInventoryMarketQuote(423).unitPrice"), 125)

    def test_close_timeout_move_and_throttle_do_not_poison_saved_data(self):
        self.lua.execute("""
            open(); link="|Hitem:423::::::9|h[Espada]|h"; assert(not request())
            link=row.link; assert(request()); close(); event('ITEM_SEARCH_RESULTS_UPDATED',key)
            open(); seconds=seconds+3; assert(request())
            results={{buyoutAmount=50,quantity=1}}; event('ITEM_SEARCH_RESULTS_UPDATED',key)
            seconds=seconds+3; assert(request()); timers[1](); timers[2](); assert(text():find('Consultando'))
            timers[3](); assert(quote().unitPrice==50); assert(text():find('no respondió'))
            results={}; event('ITEM_SEARCH_RESULTS_UPDATED',key)
        """)
        self.assertEqual(self.lua.eval("quote().unitPrice"), 50)

    def test_scan_contract_incomplete_client_cancellation_and_alias_retention(self):
        self.lua.execute("""
            function ns:OnInventoryMarketQueryDone(ok,id) completed={ ok=ok,id=id } end
            local f=C_AuctionHouse.GetItemSearchResultInfo; C_AuctionHouse.GetItemSearchResultInfo=nil; open()
            assert(select(3,request())=='unavailable'); C_AuctionHouse.GetItemSearchResultInfo=f
            assert(ns:GetInventoryMarketKey(row)=='423:28:-7:0'); assert(select(3,request())=='sent')
            close(); timers[#timers](); assert(not completed.ok and completed.id==ns:GetInventoryMarketKey(row))
            open(); seconds=seconds+3; assert(request())
            results={{buyoutAmount=0,bidAmount=8,quantity=1}}; event('ITEM_SEARCH_RESULTS_UPDATED',key)
            timers[#timers](); assert(completed.ok and quote().hasListings and not quote().unitPrice)
            assert(text():find('Sin compra inmediata'))
            local old=row.link; row.link='|Hitem:423::::::-7:1233|h[Espada]|h'; link=row.link
            seconds=seconds+3; assert(request()); results={}; event('ITEM_SEARCH_RESULTS_UPDATED',key)
            assert(not quote().hasListings); assert(not ns:GetInventoryMarketQuote(old)); assert(ns:GetInventoryMarketQuote(link))
        """)

    def test_outside_house_falls_back_to_current_slot_link_without_auction_api(self):
        self.lua.execute("""
            open(); assert(request()); results={{buyoutAmount=88,quantity=2}}
            event('ITEM_SEARCH_RESULTS_UPDATED',key); close(); C_AuctionHouse=nil
            C_Container={GetContainerItemLink=function() return link end}
            assert(quote().unitPrice==88); assert(text():find('Subasta'))
            link='|Hitem:423::::::99|h[Otra espada]|h'
            assert(not quote()); link=nil; assert(not quote())
        """)

    def test_cancel_by_owner_stops_inflight_pagination_and_ignores_late_pages(self):
        self.lua.execute("""
            open(); assert(request()); assert(not ns:CancelInventoryMarketQuote('unrelated'))
            ready=false; full=false; results={{buyoutAmount=80,quantity=3}}
            event('ITEM_SEARCH_RESULTS_UPDATED',key); assert(pages==0)
            assert(ns:CancelInventoryMarketQuote(ns:GetInventoryMarketKey(row)))
            ready=true; seconds=seconds+2
            for _,cb in ipairs(timers) do cb() end
            assert(pages==0); full=true; event('ITEM_SEARCH_RESULTS_ADDED',key)
            assert(not quote() and ns:GetInventoryMarketScanState()=='ready')
        """)


if __name__ == "__main__":
    unittest.main()
