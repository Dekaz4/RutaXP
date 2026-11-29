"""Exercise the physical bag sorter with Forever-style asynchronous bag swaps."""
import unittest
from pathlib import Path

from lupa.luajit21 import LuaRuntime


MODULE = Path(__file__).resolve().parents[1] / "RutaXP" / "InventorySort.lua"
HOST = """
ns={Inventory={},InventoryUI={}}; bags={}; cells={}; flags={}; timers={}; moves={}
now=0; NUM_BAG_SLOTS=4; Enum={BagSlotFlags={DisableAutoSort=1,ClassEquipment=2}}
function GetTime() return now end
function InCombatLockdown() return combat end
C_Timer={After=function(delay,fn) timers[#timers+1]={delay,fn} end}
function clock()
    if #timers==0 then return end
    local timer=table.remove(timers,1); now=now+timer[1]
    if ack and not freeze then ack(); ack=nil end
    timer[2]()
end
function drain() for i=1,300 do if #timers==0 then return end; clock() end; error("never finished") end
function addbag(b, size, family) bags[b]={size,family}; cells[b]={} end
function put(b,s,id,group,count,bound,link)
    cells[b][s]={itemID=id, advice=group or "keep", itemName=string.format("%04d",id),
        hyperlink=link or ("item:"..id), isBound=bound==true,isLocked=false,stackCount=count or 1}
end
function ns.Inventory:GetItem(b,s)
    local i=cells[b][s]
    return {bag=b,slot=s,itemID=i.itemID, link=i.hyperlink, count=i.stackCount,name=i.itemName,
            classID=0,advice=i.advice,custom=i.custom,category=i.category}
end
local priorities={keep=1,review=1,sell=2,discard=3}
function ns.InventoryUI:CompareItems(a,b,g,o)
    local function grouping(i)
        if g=="advice" then return priorities[i.advice] end
        if g=="custom" then return i.custom or "~" end
        if g=="category" then return i.category or "~" end
        if g=="bag" then return i.bag end
        return 1
    end
    if grouping(a)~=grouping(b) then return grouping(a)<grouping(b) end
    if o=="count" and a.count~=b.count then return a.count>b.count end
    if o=="market" then
        local x,y=a.quote and a.quote.unitPrice or -1,b.quote and b.quote.unitPrice or -1
        if x~=y then return x>y end
    end
    return a.name<b.name
end
function ns:GetInventoryDisplayQuote(link,b,s)
    marketReads=(marketReads or 0)+1; return {unitPrice=cells[b][s].itemID}
end
function GetCursorInfo() if foreign then return foreign end; if held then return "item", held[3].itemID end end
function ClearCursor() clears=(clears or 0)+1; held=nil; foreign=nil end
C_Container={}
function C_Container.GetContainerNumSlots(b) return bags[b] and bags[b][1] or 0 end
function C_Container.GetContainerNumFreeSlots(b) return 0,bags[b][2] end
function C_Container.GetBackpackAutosortDisabled() return ignore0==true end
function C_Container.GetBagSlotFlag(b,f) return flags[b] and flags[b][f] or false end
function C_Container.GetContainerItemInfo(b,s) return cells[b][s] end
function C_Container.PickupContainerItem(b,s)
    assert(not combat and not foreign and b>=0 and b<=4)
    if not held then
        if rejectPickup then return end
        held = {b,s,assert(cells[b][s])}; return
    end
    if rejectDrop then error("blocked") end
    local from,slot,item=unpack(held)
    local dst=cells[b][s]; held=nil
    moves[#moves+1]={from,slot,b,s}
    assert(not ack, "started another move before acknowledgement")
    item.isLocked=true; if dst then dst.isLocked=true end
    ack=function()
        item.isLocked=false; if dst then dst.isLocked=false end
        if dst and item.itemID==dst.itemID and mergeStacks then
            assert(item.isBound==dst.isBound and item.hyperlink==dst.hyperlink,"attempted unsafe merge")
            local n=math.min(item.stackCount,20-dst.stackCount)
            item.stackCount=item.stackCount-n;dst.stackCount=dst.stackCount+n
            if item.stackCount==0 then cells[from][slot]=nil end
        else
            cells[b][s],cells[from][slot]=item,dst
        end
    end
end
function item(b,s) return cells[b] and cells[b][s] and cells[b][s].itemID end
function ids(b)
    local out={};for i=1,bags[b][1] do out[i]=item(b,i) or "-" end;return table.concat(out,",")
end
"""


class PhysicalBagSortTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(HOST)
        self.g = self.lua.globals()
        self.lua.execute(MODULE.read_text(encoding="utf8"), "RutaXP", self.g.ns)
        self.lua.execute("sort=ns.InventorySort")

    def test_real_slot_order_compaction_multiple_bags_and_idempotence(self):
        self.lua.execute("""
            addbag(0,3,0); addbag(1,2,0)
            put(0,1,16,"discard"); put(0,3,12,"sell")
            put(1,1,50,"review"); put(1,2,7,"keep")
            assert(sort:Start("advice","name")); drain()
            assert(ids(0)=="7,50,12" and ids(1)=="16,-")
            local n=#moves; assert(sort:Start("advice","name")); drain(); assert(#moves==n)
            assert(not sort:IsRunning() and not held)
        """)

    def test_restricted_bags_keyring_and_bank_are_untouched(self):
        self.lua.execute("""
            addbag(0,2,0); addbag(1,1,64); addbag(2,1,nil); addbag(3,2,0); addbag(4,1,0)
            addbag(5,1,0); addbag(-2,1,0); addbag(-1,1,0)
            ignore0=true;flags[4]={[1]=true};put(0,2,1);put(1,1,4);put(2,1,8)
            put(3,2,14);put(4,1,5);put(5,1,3);put(-2,1,7);put(-1,1,9)
            assert(sort:Start("none","name")); drain(); assert(#moves==1)
            assert(ids(0)=="-,1" and ids(3)=="14,-")
            flags[4]={[2]=true}; assert(sort:Start("none","name")); drain(); assert(#moves==1)
            ignore0=false;C_Container.GetBackpackSellJunkDisabled=function() return true end
            assert(sort:Start("none","name"));drain();assert(ids(0)=="-,1" and #moves==1)
        """)

    def test_custom_groups_cached_prices_and_per_bag_scope(self):
        self.lua.execute("""
            addbag(0,2,0); addbag(1,2,0)
            put(0,1,2);put(1,1,7);put(1,2,5)
            cells[0][1].custom="B";cells[1][1].custom="A";cells[1][2].custom="A"
            assert(sort:Start("bag","market"));drain(); assert(ids(0)=="2,-" and ids(1)=="7,5")
            assert(marketReads==3)
            assert(sort:Start("custom","name"));drain(); assert(ids(0)=="5,7" and ids(1)=="2,-")
        """)

    def test_same_id_uses_safe_scratch_or_validates_server_merge(self):
        self.lua.execute("""
            mergeStacks=true;addbag(0,3,0)
            put(0,1,3,"keep",1,true);put(0,2,3,"keep",7,false);put(0,3,12)
            assert(sort:Start("none","count"));drain()
            assert(cells[0][1].stackCount==7 and not cells[0][1].isBound)
            assert(cells[0][2].stackCount==1 and cells[0][2].isBound and ids(0)=="3,3,12")
            addbag(0,2,0);put(0,1,6,"keep",3);put(0,2,6,"keep",6)
            local n=#moves;assert(sort:Start("none","count"));drain()
            assert(ids(0)=="6,-" and cells[0][1].stackCount==9 and #moves==n+1)
        """)

    def test_busy_cursor_locked_slot_combat_refused_pickup_and_owned_cursor(self):
        self.lua.execute("""
            addbag(0,2,0);put(0,2,8)
            foreign="spell";assert(not sort:Start("advice","name"));assert(not clears and #moves==0)
            foreign=nil;combat=true;assert(not sort:Start("advice","name"));combat=false
            function SpellIsTargeting() return targeting end
            targeting=true;assert(not sort:Start("advice","name"));assert(#moves==0);targeting=false
            cells[0][2].isLocked=true;assert(sort:Start("advice","name"));clock();assert(#moves==0)
            cells[0][2].isLocked=false;rejectDrop=true;drain()
            assert(#moves==0 and clears==1 and not held and ids(0)=="-,8")
            rejectDrop=false;rejectPickup=true;sort:Start("advice","name");drain();assert(clears==1 and not held)
        """)

    def test_unknown_binding_and_distinct_variants_never_merge(self):
        self.lua.execute("""
            addbag(0,2,0);mergeStacks=true;put(0,1,5,"keep",2,false,"item:5:a")
            put(0,2,5,"keep",3,true,"item:5:b");cells[0][1].isBound=nil
            sort:Start("none","count");drain();assert(#moves==0)
            cells[0][1].isBound=false;sort:Start("none","count");drain()
            assert(#moves==0 and sort:GetStatus():find("libre",1,true))
        """)

    def test_revalidates_external_changes_stops_on_cancel_timeout_or_combat(self):
        self.lua.execute("""
            addbag(0,4,0);put(0,1,8);put(0,2,7);put(0,3,6);put(0,4,5)
            assert(sort:Start("none","name"));assert(#moves==1);put(0,2,90);clock()
            assert(not sort:IsRunning() and #moves==1 and item(0,2)==90)
            sort:Start("none","name");sort:Stop();local n=#moves;drain();assert(#moves==n)
            sort:Start("none","name");combat=true;n=#moves;drain()
            assert(not sort:IsRunning() and #moves==n);combat=false
            put(0,1,99);freeze=true;sort:Start("none","name");n=#moves;drain()
            assert(not sort:IsRunning() and #moves==n and sort:GetStatus():find("confirm",1,true))
        """)
