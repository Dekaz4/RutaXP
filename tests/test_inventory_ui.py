"""Exercise the organizer through the actual bag button and its selection controls."""
import unittest

from lupa.lua51 import LuaRuntime

from test_addon import ADDON, TOOLTIP_STUBS, UI_STUBS
from test_dungeon_preparation_ui import HOST


class InventoryUITests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.run_lua = self.lua.execute
        self.run_lua(UI_STUBS + TOOLTIP_STUBS + HOST + """
            local methods = getmetatable(UIParent).__index
            for _, key in ipairs({"SetFontString", "SetNormalFontObject", "SetDisabledFontObject"}) do
                methods[key] = function() end
            end
            methods.IsVisible = methods.IsShown
            function methods:GetUnboundedStringWidth() return self.textWidth or 0 end
            ContainerFrame1 = CreateFrame("Frame", "ContainerFrame1", UIParent)
            ContainerFrameCombinedBags = CreateFrame("Frame", "ContainerFrameCombinedBags", UIParent)
            for _, bag in ipairs({ContainerFrame1, ContainerFrameCombinedBags}) do
                bag.TitleContainer = CreateFrame("Frame", nil, bag)
                bag.TitleContainer.TitleText = bag.TitleContainer:CreateFontString()
                bag.TitleContainer:SetSize(bag == ContainerFrame1 and 119 or 371, 20)
                bag.TitleContainer.TitleText.textWidth = bag == ContainerFrame1 and 43 or 102
            end
            SlashCmdList, inventory, quotes = {}, {}, {}
            reads, lookups, sorts = 0, 0, 0
            ns.Inventory = {categoryLabels={quest="Misión", misc="Otros"},
                adviceLabels={keep="Tener", review="Tener", sell="Vender", discard="Tirar"}}
            function ns.Inventory:ListItems() reads=reads+1; return inventory end
            function ns.Inventory:SetProtected(id, value)
                for _, item in ipairs(inventory) do
                    if item.itemID == id then item.isProtected=value end
                end
            end
            function ns:GetInventoryDisplayQuote(link) return quotes[link] end
            function ns:GetInventoryCompactPrice(item)
                local quote = item.quote
                return quote and quote.unitPrice and (quote.unitPrice .. "|Tcoin|t") or nil
            end
            function GameTooltip:SetHyperlink(link) self.lines={link} end
            function ns:GetInventoryMarketText(link) return quotes[link] and "Hace un día" or "Sin cotización" end
            function ns:IsInventoryAuctionOpen() return auction end
            function ns:GetInventoryMarketScanState() return busy and "busy" or auction and "ready" or "closed" end
            function ns:RequestInventoryMarketQuote() lookups=lookups+1; return true, "Consultando…" end
            ns.InventoryScan={}
            function ns.InventoryScan:Start() scanning=true; return true end
            function ns.InventoryScan:Stop() scanning=false end
            function ns.InventoryScan:Progress() if scanning then return 0,4 end end
            C_Container = {SortBags=function() sorts=sorts+1 end}
            function InCombatLockdown() return combat end
            function GetCursorInfo() return cursor end
            function update(event)
                for _, f in ipairs(frames) do
                    if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event) end
                    if f.scripts.OnUpdate then f.scripts.OnUpdate(f, .2) end
                end
            end
            for n=1,12 do
                inventory[n] = {bag=0,slot=n,itemID=n,link="item:"..n,name=string.format("Objeto %02d",n),
                    count=n, category=n==1 and "quest" or "misc",advice=n==1 and "keep" or "review", bound=n==1}
            end
        """)
        self.run_lua((ADDON / "InventoryUI.lua").read_text(encoding="utf-8-sig"), "RutaXP", self.lua.globals().ns)
        self.run_lua((ADDON / "InventoryTooltip.lua").read_text(encoding="utf-8-sig"), "RutaXP", self.lua.globals().ns)
        self.run_lua("""
            login()
            function launcher(bag)
                local found
                for _, frame in ipairs(frames) do
                    if frame.parent == bag.TitleContainer and frame.kind == "Button" then
                        assert(not found, "duplicate bag button")
                        found = frame
                    end
                end
                return found
            end
            local firstButton = launcher(ContainerFrameCombinedBags)
            assert(firstButton and reads==0)
            leftClick(firstButton)
            ui=ns.InventoryUI
        """)

    def test_combined_and_separate_headers_keep_native_title_controls_accessible(self):
        self.run_lua("""
            update("BAG_OPEN"); update("PLAYER_REGEN_ENABLED")
            local bag, small = ContainerFrameCombinedBags, ContainerFrame1
            local button, compact = launcher(bag), launcher(small)
            assert(button:GetText()=="Inventario" and button:GetHeight() <= bag.TitleContainer:GetHeight())
            assert(button.point[1]=="LEFT" and button.point[2]==bag.TitleContainer and button.point[3]=="LEFT")
            assert(button.point[4] + button:GetWidth() < (bag.TitleContainer:GetWidth()-102)/2)
            assert(compact:GetWidth()==18 and compact:GetText()=="")
            compact.scripts.OnEnter(compact); assert(GameTooltip.lines[1]=="Organizador de inventario")
            leftClick(compact); assert(not ui.frame:IsShown()); leftClick(button); assert(ui.frame:IsShown())
            local title = bag.TitleContainer.TitleText
            bag.TitleContainer:SetWidth(136); bag.TitleContainer.scripts.OnSizeChanged()
            assert(button:GetWidth()==18 and title.point[2]==button and title.point[3]=="RIGHT")
            bag.TitleContainer:SetWidth(371); bag.TitleContainer.scripts.OnSizeChanged()
            assert(button:GetText()=="Inventario" and title.point[2]==bag.TitleContainer)
        """)

    def test_filter_groups_and_paging_persist_without_moving_items(self):
        self.run_lua("""
            assert(ui.pages==2 and reads==1 and sorts==0 and #ui.rows==8)
            leftClick(ui.next); assert(ui.page==2 and ui.rows[1].item.slot==9)
            leftClick(ui.group); leftClick(ui.menu.rows[4])
            leftClick(ui.sort); leftClick(ui.menu.rows[2])
            assert(ui.page==1 and ui.rows[1].item.slot==12)
            ChangeText(ui.search, "08"); assert(ui.pages==1 and ui.rows[1].item.slot==8)
            ChangeText(ui.search, ""); leftClick(ui.filter); leftClick(ui.menu.rows[3])
            assert(ui.rows[1].item.slot==12 and ui.filter:GetText()=="Ver · Tener")
            SlashCmdList.RUTAXPINVENTORY(); update("BAG_UPDATE")
            assert(not ui.frame:IsShown() and reads==1)
            SlashCmdList.RUTAXPINVENTORY()
            assert(ui.rows[1].item.slot==12 and ns.char.inventory.sortBy=="count" and sorts==0)
        """)

    def test_rows_show_only_decision_and_coins_with_details_on_click(self):
        self.run_lua("""
            inventory[2].advice="sell"; inventory[2].reason="Lo compra un mercader."
            quotes[inventory[2].link]={unitPrice=25,reference=true}
            inventory[3].advice="discard"
            update("BAG_UPDATE")
            local first, second, third=ui.rows[1],ui.rows[2],ui.rows[3]
            assert(second.price:GetText()=="25|Tcoin|t" and second.advice:GetText()=="Vender")
            assert(third.price:GetText()=="" and third.advice:GetText()=="Tirar")
            assert(first.price:GetText()=="" and first.advice:GetText()=="Tener")
            second.scripts.OnEnter(second)
            assert(#GameTooltip.lines==2 and GameTooltip.lines[2]=="Vender  25|Tcoin|t")
            first.scripts.OnEnter(first)
            assert(#GameTooltip.lines==2 and GameTooltip.lines[2]=="Tener")
            leftClick(second); assert(ui.detail.reason:GetText():find(inventory[2].reason,1,true))
            ns.char.inventory.filter="review"; update("BAG_UPDATE")
            assert(ui.filter:GetText()=="Ver · Tener" and ui.rows[1].item.slot==1 and ui.rows[2].item.slot==4)
            assert(lookups==0)
        """)

    def test_market_detail_protection_and_slot_replacement(self):
        self.run_lua("""
            leftClick(ui.rows[2]); assert(not ui.detail.lookup:IsEnabled())
            assert(ui.detail.market:GetText()==ns:GetInventoryMarketText(ui.current.link) and lookups==0)
            auction=true; ns:RefreshInventoryMarket(); update("AUCTION_HOUSE_SHOW")
            assert(ui.detail.lookup:IsEnabled()); leftClick(ui.detail.lookup); assert(lookups==1)
            leftClick(ui.scan); assert(ui.scan:GetText()=="Cancelar 0/4" and not ui.detail.lookup:IsEnabled())
            leftClick(ui.scan); assert(not scanning and ui.detail.lookup:IsEnabled())
            leftClick(ui.detail.protect); assert(inventory[2].isProtected)
            leftClick(ui.rows[1]); assert(not ui.detail.lookup:IsEnabled())
            assert(ui.detail.market:GetText()=="Objeto ligado")
            inventory[1]={bag=0,slot=1,itemID=41,link="item:41",name="Nuevo",advice="review",category="misc"}
            update("BAG_UPDATE"); assert(not ui.current and not ui.detail.protect:IsEnabled())
        """)

    def test_looting_and_browsing_never_organize_physical_bags(self):
        self.run_lua("""
            update("BAG_UPDATE"); leftClick(ui.rows[3]); assert(sorts==0)
            combat=true; update("PLAYER_REGEN_DISABLED"); assert(not ui.sortBags:IsEnabled())
            ui.sortBags.scripts.OnClick(); assert(sorts==0)
            combat=false; update("PLAYER_REGEN_ENABLED")
            cursor="item"; leftClick(ui.sortBags); assert(sorts==0)
            cursor=nil; leftClick(ui.sortBags); assert(sorts==1 and not ui.current)
            ui.tips:SetChecked(false); leftClick(ui.tips); assert(ns.char.inventory.showBagTooltip==false)
            SlashCmdList.RUTAXPINVENTORY(); SlashCmdList.RUTAXPINVENTORY()
            assert(not ui.tips:GetChecked())
        """)

    def test_player_groups_persist_and_can_be_removed_per_item(self):
        self.run_lua("""
            leftClick(ui.rows[1])
            ChangeText(ui.detail.groupName, "  Mi pícaro  "); leftClick(ui.detail.saveGroup)
            assert(ns.char.inventory.groupBy=="custom" and ns.char.inventory.customGroups[1]=="Mi pícaro")
            assert(ui.rows[1].group:GetText()=="Mi pícaro" and sorts==0)
            SlashCmdList.RUTAXPINVENTORY(); SlashCmdList.RUTAXPINVENTORY()
            leftClick(ui.rows[1]); assert(ui.detail.groupName:GetText()=="Mi pícaro")
            ChangeText(ui.detail.groupName, ""); leftClick(ui.detail.saveGroup)
            assert(not ns.char.inventory.customGroups[1] and ui.rows[1].group:GetText()=="Sin grupo")
        """)
