"""Replay a bag valuation against the shipping market reader and scan queue."""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime


ADDON = Path(__file__).resolve().parents[1] / "RutaXP"


class BagScanTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
            ns = {Inventory={}, char={}, db={}, Print=function() end, RefreshInventoryMarket=function() end}
            slots, frames, timers, requests = {}, {}, {}, {}
            function add(id, suffix, bound)
                local slot=#slots+1
                slots[slot]={bag=0, slot=slot, itemID=id, link="item:"..id..":"..suffix, suffix=suffix, bound=bound}
            end
            function ns.Inventory:ListItems() return slots end
            function ns.Inventory:GetItem(bag, slot) return slots[slot] end
            function CreateFrame()
                local f={events={}, RegisterEvent=function(s,e) s.events[e]=true end,
                    UnregisterEvent=function(s,e) s.events[e]=nil end,
                    SetScript=function(s,e,fn) s.run=fn end}
                frames[#frames+1]=f
                return f
            end
            function fire(e,...)
                for _,f in ipairs(frames) do if f.events[e] then f:run(e,...) end end
            end
            clock=9000
            function GetTime() return clock end
            GetServerTime=GetTime
            function GetRealmName() return "Maduro" end
            function UnitExists() return true end
            function UnitFactionGroup() return "Alliance" end
            C_Timer={After=function(seconds,fn) timers[#timers+1]={at=clock+seconds,fn=fn} end}
            function tick(elapsed)
                for s=0,elapsed do
                    if s>0 then clock=clock+1 end
                    for i=#timers,1,-1 do
                        if timers[i].at <= clock then table.remove(timers,i).fn() end
                    end
                end
            end
            function hooksecurefunc(obj, name, hook)
                local old=obj[name]
                obj[name]=function(...) old(...); hook(...) end
            end
            ItemLocation={CreateFromBagAndSlot=function(_,b,s) return slots[s] end}
            C_Item={GetItemLink=function(i) return i.link end}
            function yes() return true end
            function none() end
            Enum={AuctionHouseSortOrder={Price=0}}
            C_AuctionHouse={
                GetItemKeyFromItem=function(i) return {itemID=i.itemID,itemSuffix=i.suffix} end,
                IsSellItemValid=function(i) return i.itemID~=17 end,
                IsThrottledMessageSystemReady=function() return not limited end,
                SendSearchQuery=function(key) requests[#requests+1]=key end, SendBrowseQuery=none,
                RequestMoreItemSearchResults=none, RequestMoreCommoditySearchResults=none,
                HasFullItemSearchResults=yes, HasFullCommoditySearchResults=yes,
                GetNumItemSearchResults=function() return 1 end, GetNumCommoditySearchResults=function() return 1 end,
                GetCommoditySearchResultInfo=function() return {unitPrice=20} end,
                GetItemSearchResultInfo=function() return {buyoutAmount=750} end,
            }
            function respond() fire('ITEM_SEARCH_RESULTS_UPDATED', requests[#requests]); tick(1) end
        """)
        for filename in ("InventoryMarket.lua", "InventoryScan.lua"):
            self.lua.execute((ADDON / filename).read_text(encoding="utf8"), "RutaXP", self.lua.globals().ns)
        self.lua.execute("scan=ns.InventoryScan")

    def test_one_request_per_variant_ignores_bound_unsellable_duplicate_and_fresh(self):
        self.lua.execute("""
            add(9,1); add(9,1); add(9,2); add(16,1,true); add(17,1)
            assert(not scan:Start()); fire('AUCTION_HOUSE_SHOW'); assert(scan:Start())
            tick(0); assert(#requests==1 and requests[1].itemSuffix==1)
            respond(); tick(3); assert(#requests==2 and requests[2].itemSuffix==2)
            respond(); tick(1); assert(scan:Progress()==nil)
            assert(ns:GetInventoryMarketQuote(slots[3]).unitPrice==750 and not scan:Start())
            tick(61); assert(scan:Start()); tick(1); assert(#requests==3)
        """)

    def test_cancel_during_query_and_resume_or_close_while_throttled(self):
        self.lua.execute("""
            add(42,0); add(45,0); fire('AUCTION_HOUSE_SHOW'); assert(scan:Start()); tick(0)
            scan:Stop(); respond(); tick(4); assert(#requests==1 and scan:Progress()==nil)
            limited=true; assert(scan:Start()); tick(2); assert(#requests==1)
            fire('AUCTION_HOUSE_CLOSED'); limited=false; tick(5)
            assert(#requests==1 and scan:Progress()==nil)
        """)

    def test_follows_native_search_and_slot_changes_without_mispricing(self):
        self.lua.execute("""
            add(9,0); add(10,0); fire('AUCTION_HOUSE_SHOW'); assert(scan:Start()); tick(0)
            slots[2].itemID=11; slots[2].link='item:11:0'
            respond(); tick(4); assert(#requests==1 and scan:Progress()==nil)
            assert(not ns:GetInventoryMarketQuote(slots[2]))
            assert(scan:Start()); C_AuctionHouse.SendBrowseQuery({})
            tick(3); assert(#requests==1 and scan:Progress()==nil)
        """)

    def test_timeout_keeps_pending_prices_unknown_and_frees_queue(self):
        self.lua.execute("""
            add(9,0); add(10,0); fire('AUCTION_HOUSE_SHOW'); assert(scan:Start()); tick(0)
            tick(20); assert(#requests==1 and scan:Progress()==nil)
            assert(not ns:GetInventoryMarketQuote(slots[1])); assert(scan:Start())
        """)
