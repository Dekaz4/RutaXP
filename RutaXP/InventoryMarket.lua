local _, ns = ...

local houseNames = { Alliance = "Alianza", Horde = "Horda", Neutral = "neutral" }
local auctionOpen, house, pending, lastError
local nextQuery = 0

local function refresh()
    if ns.RefreshInventoryMarket then ns:RefreshInventoryMarket() end
end

local function now()
    return GetServerTime and GetServerTime() or time()
end

local function realmScope()
    local realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName()
    if not realm or realm == "" then return nil end
    return table.concat({ GetCurrentRegion and GetCurrentRegion() or "", GetRealmID and GetRealmID() or "", realm }, ":")
end

local houseByNPC
local function auctioneerHouse()
    if not (UnitExists and UnitExists("npc")) then return nil end
    local guid = UnitGUID and UnitGUID("npc")
    local npc = guid and tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
    if npc and ns.worldMapServiceData then
        if not houseByNPC then
            houseByNPC = {}
            local factions = { A = "Alliance", H = "Horde", AH = "Neutral" }
            for _, zone in pairs(ns.worldMapServiceData) do
                for _, row in ipairs(zone) do
                    if row[1] == "auctioneer" and row[9] then houseByNPC[row[9]] = factions[row[2]] end
                end
            end
        end
        if houseByNPC[npc] then return houseByNPC[npc] end
    end
    local faction = UnitFactionGroup and UnitFactionGroup("npc")
    return houseNames[faction] and faction or nil
end

local function currentHouse()
    if auctionOpen then
        if not house then
            house = auctioneerHouse()
            if house and ns.char then ns.char.inventoryAuctionHouse = house end
        end
        return house
    end
    local last = ns.char and ns.char.inventoryAuctionHouse
    return houseNames[last] and last or UnitFactionGroup and UnitFactionGroup("player")
end

local function itemID(value)
    return tonumber(value) or type(value) == "string" and tonumber(value:match("item:(%d+)"))
end

local function arguments(value, bag, slot)
    if type(value) == "table" then return value.link or value.itemID, value.bag, value.slot end
    return value, bag, slot
end

local function itemString(value)
    return type(value) == "string" and value:match("item:[%d:%-]+")
end

local function keyID(key)
    return table.concat({ key.itemID, key.itemLevel or 0, key.itemSuffix or 0, key.battlePetSpeciesID or 0 }, ":")
end

local function slotLink(bag, slot, location)
    local bySlot = C_Container and C_Container.GetContainerItemLink or GetContainerItemLink
    if bySlot then
        local ok, link = pcall(bySlot, bag, slot)
        if ok then return link end
    end
    if not (C_Item and C_Item.GetItemLink and ItemLocation and ItemLocation.CreateFromBagAndSlot) then return nil end
    location = location or ItemLocation:CreateFromBagAndSlot(bag, slot)
    if C_Item.DoesItemExist and not C_Item.DoesItemExist(location) then return nil end
    local ok, link = pcall(C_Item.GetItemLink, location)
    if ok then return link end
end

local function bagKey(value, bag, slot)
    local id = itemID(value)
    if not id or id <= 0 then return nil end
    if bag == nil or slot == nil then
        -- Only an unqualified ID can describe the base commodity key without a bag slot.
        if tonumber(value) then return { itemID = id } end
        return nil
    end
    if not (ItemLocation and ItemLocation.CreateFromBagAndSlot and C_AuctionHouse and C_AuctionHouse.GetItemKeyFromItem) then return nil end
    local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
    if C_Item and C_Item.DoesItemExist and not C_Item.DoesItemExist(location) then return nil end
    local requested = itemString(value)
    if requested and itemString(slotLink(bag, slot, location)) ~= requested then return nil end
    local ok, key = pcall(C_AuctionHouse.GetItemKeyFromItem, location)
    if ok and key and key.itemID == id then return key, location end
end

local function records(realm, faction, create)
    if not realm or not faction or not ns.db then return nil end
    local markets = ns.db.inventoryAuctions
    if type(markets) ~= "table" then
        if not create then return nil end
        markets = {}
        ns.db.inventoryAuctions = markets
    end
    local scope = realm .. ":" .. faction
    if create and type(markets[scope]) ~= "table" then markets[scope] = {} end
    return type(markets[scope]) == "table" and markets[scope] or nil
end

function ns:IsInventoryAuctionOpen()
    return auctionOpen == true
end

function ns:GetInventoryMarketKey(value, bag, slot)
    local key = bagKey(arguments(value, bag, slot))
    if key then return keyID(key) end
end

local function localQuote(faction, key, value, bag, slot)
    local quotes = records(realmScope(), faction)
    if not quotes then return nil end
    local id = key and keyID(key)
    if not id and quotes.links then
        local requested = itemString(value)
        if requested and (bag == nil or (slot ~= nil and itemString(slotLink(bag, slot)) == requested)) then
            id = quotes.links[requested]
        end
    end
    local quote = quotes[id]
    if type(quote) == "table" and type(quote.seenAt) == "number" then return quote end
end

-- The manual scanner needs the timestamp of an actual search at this house.
function ns:GetInventoryMarketQuote(value, bag, slot)
    value, bag, slot = arguments(value, bag, slot)
    return localQuote(currentHouse(), bagKey(value, bag, slot), value, bag, slot)
end

local function bonusKey(link)
    local encoded = itemString(link)
    if not encoded then return nil end
    local index, count, bonuses = 0, nil, {}
    for field in (encoded:sub(6) .. ":"):gmatch("([^:]*):") do
        index = index + 1
        if index == 13 then
            count = tonumber(field)
            if not count or count <= 0 or count > 64 then return nil end
        elseif count then
            if not field:match("^[1-9]%d*$") then return nil end
            bonuses[#bonuses+1] = field
            if #bonuses == count then return table.concat(bonuses, ",") end
        end
    end
end

local function publishedQuote(value, key, faction)
    if not (RutaXPMarketData and ns.GetInventoryForeverMarket and houseNames[faction]) then return end
    local region, ruleset = ns:GetInventoryForeverMarket()
    if not region then return end
    local snapshot = RutaXPMarketData[table.concat({region, ruleset, faction:lower()}, ":")]
    local id = itemID(value)
    if not (id and snapshot and type(snapshot.ts) == "number" and snapshot.ts > 0
        and snapshot.ts <= now() + 300 and type(snapshot.prices) == "table") then return end
    if key and (key.battlePetSpeciesID or 0) ~= 0 then return end
    local bonus = bonusKey(value)
    local variants = bonus and snapshot.variants and snapshot.variants[id]
    local price = variants and variants[bonus]
    local baseReference = false
    if not price then
        price = snapshot.prices[id]
        baseReference = bonus ~= nil or not ns:IsInventoryBaseMarketItem(value, key)
    end
    if type(price) ~= "number" or price <= 0 then return end
    return {unitPrice=price, seenAt=snapshot.ts, house=faction, source="Umbral Market",
        reference=true, baseReference=baseReference}
end

local function ageSeconds(q)
    if q.seenAt then return math.max(0, now() - q.seenAt) end
    if q.ageDays then return (q.ageDays + 1) * 86400 - 1 end
    return math.huge
end

local function preferred(first, other)
    if not first then return other end
    if not other then return first end
    -- An exact match beats a price for the generic item, even if older.
    if first.baseReference and not other.baseReference then return other end
    if other.baseReference and not first.baseReference then return first end
    return ageSeconds(other) < ageSeconds(first) and other or first
end

function ns:GetInventoryDisplayQuote(value, bag, slot)
    value, bag, slot = arguments(value, bag, slot)
    if bag ~= nil and type(value) == "string" and itemString(slotLink(bag, slot)) ~= itemString(value) then return end
    local faction
    if auctionOpen then faction = currentHouse()
    elseif UnitFactionGroup then faction = UnitFactionGroup("player") end
    if not houseNames[faction] then return end
    local key = bagKey(value, bag, slot)
    local observed = localQuote(faction, key, value, bag, slot)
    local published = publishedQuote(value, key, faction)
    local external = self.GetInventoryProviderQuote and self:GetInventoryProviderQuote(value, key, faction)
    local quote = preferred(published, external)
    if not quote and not auctionOpen and currentHouse() ~= faction then
        return localQuote(currentHouse(), key, value, bag, slot) or observed
    end
    quote = preferred(observed, quote)
    if quote and quote.credit then
        -- The attribution is shown only in the full details. Keep an independent
        -- estimate for the single-coin view, never an unattributed provider price.
        quote.compactFallback = preferred(observed, published)
    end
    return quote
end

local function money(copper)
    if GetCoinTextureString then return GetCoinTextureString(copper) end
    return ("%do %dp %dc"):format(math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100)
end

function ns:GetInventoryCompactPrice(item)
    if item.bound then return end
    local quote = item.quote or self:GetInventoryDisplayQuote(item)
    -- Base-item estimates and prices that require an inline credit belong in
    -- the detailed panel. An observed price for the exact variant still fits.
    if quote and quote.credit then quote = quote.compactFallback or self:GetInventoryMarketQuote(item) end
    if quote and quote.baseReference then quote = self:GetInventoryMarketQuote(item) end
    local copper = quote and quote.unitPrice
    if type(copper) ~= "number" or not (copper >= 1 and copper < math.huge) then return end
    local unit, icon = 1, "Copper"
    if copper >= 10000 then unit, icon = 10000, "Gold"
    elseif copper >= 100 then unit, icon = 100, "Silver" end
    local amount = ("%.2f"):format(copper / unit):gsub("0+$", ""):gsub("[.,]$", ""):gsub("%.", ",")
    local coin = " |TInterface\\MoneyFrame\\UI-" .. icon .. "Icon:12:12"
    if (quote.seenAt or quote.ageDays) and ageSeconds(quote) >= 48 * 3600 then
        return "|cff999999~" .. amount .. "|r" .. coin .. ":0:0:16:16:0:16:0:16:150:150:150|t"
    end
    return amount .. coin .. "|t"
end

function ns:GetInventoryMarketAge(seen)
    if type(seen) ~= "number" then return nil end
    local seconds = math.max(0, now() - seen)
    if seconds < 60 then return "hace " .. seconds .. " s" end
    if seconds < 3600 then return "hace " .. math.floor(seconds / 60) .. " min" end
    if seconds < 86400 then return "hace " .. math.floor(seconds / 3600) .. " h" end
    return "hace " .. math.floor(seconds / 86400) .. " d"
end

function ns:GetInventoryMarketText(value, bag, slot)
    value, bag, slot = arguments(value, bag, slot)
    local key = (pending or lastError) and bagKey(value, bag, slot)
    local id = key and keyID(key)
    if pending and pending.id == id then return "Consultando subasta…" end
    local quote = self:GetInventoryDisplayQuote(value, bag, slot)
    local errorText = auctionOpen and lastError and lastError.id == id and lastError.text
    if not quote then return errorText or "Subasta · Sin cotización" end
    if quote.reference then
        local age = self:GetInventoryMarketAge(quote.seenAt)
        if not age and quote.ageDays then age = quote.ageDays == 0 and "hoy" or ("hace " .. quote.ageDays .. " d") end
        local label = quote.baseReference and "Mercado aprox. (objeto base)" or "Mercado aprox."
        local source = quote.credit or quote.source
        if quote.snapshot then source = source .. " (copia incluida)" end
        return table.concat({label, money(quote.unitPrice) .. "/ud.", houseNames[quote.house],
            age or "fecha desconocida", source}, " · ")
    end
    local price = quote.unitPrice and money(quote.unitPrice) .. "/ud." or
        (quote.hasListings == false and "Sin ofertas" or "Sin compra inmediata")
    local result = "Subasta · " .. price .. " · " .. (houseNames[quote.house] or "") .. " · " .. self:GetInventoryMarketAge(quote.seenAt)
    return errorText and (result .. " · " .. errorText) or result
end

local function notify(query, success)
    if not ns.OnInventoryMarketQueryDone then return end
    C_Timer.After(0, function() ns:OnInventoryMarketQueryDone(success, query.id) end)
end

local function fail(query, text, rejected)
    if pending ~= query then return end
    pending = nil
    lastError = { id = query.id, text = text }
    if not rejected then notify(query, false) end
    refresh()
end

function ns:CancelInventoryMarketQuote(id)
    if not pending or pending.id ~= id then return false end
    -- The sent request cannot be recalled. Detach it before pending pages or the timeout can run.
    pending, lastError = nil, nil
    refresh()
    return true
end

local messages = {
    closed = "Abre una casa de subastas para consultar precios.",
    unavailable = "Este cliente no ofrece consultas de subasta.",
    busy = "Hay una consulta en curso.",
    ["unknown-house"] = "No se pudo identificar la subasta. Vuelve a hablar con el subastador.",
    throttled = "La casa de subastas está ocupada. Vuelve a intentarlo en unos segundos.",
}

function ns:GetInventoryMarketScanState()
    local api = C_AuctionHouse
    if not auctionOpen then return "closed" end
    if not (api and api.SendSearchQuery and api.GetItemKeyFromItem and C_Timer and C_Timer.After
        and Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price
        and api.GetNumCommoditySearchResults and api.GetNumItemSearchResults
        and api.GetCommoditySearchResultInfo and api.GetItemSearchResultInfo
        and api.HasFullCommoditySearchResults and api.HasFullItemSearchResults
        and api.RequestMoreCommoditySearchResults and api.RequestMoreItemSearchResults) then
        return "unavailable"
    end
    if pending then return "busy" end
    local realm, faction = realmScope(), currentHouse()
    if not realm or not faction then return "unknown-house" end
    local remaining = nextQuery - GetTime()
    if remaining > 0 then return "throttled", remaining end
    if api.IsThrottledMessageSystemReady and not api.IsThrottledMessageSystemReady() then return "throttled", 1 end
    return "ready"
end

function ns:RequestInventoryMarketQuote(value, bag, slot)
    value, bag, slot = arguments(value, bag, slot)
    local state = self:GetInventoryMarketScanState()
    if state ~= "ready" then return false, messages[state], state end
    local key, location = bagKey(value, bag, slot)
    if not key or bag == nil or slot == nil then return false, "Selecciona de nuevo el objeto de la bolsa.", "invalid" end
    local api = C_AuctionHouse
    local query = { key = key, id = keyID(key), realm = realmScope(), house = currentHouse(), link = itemString(value) }
    if api.GetItemCommodityStatus and Enum.ItemCommodityStatus then
        local status = api.GetItemCommodityStatus(location)
        if status == Enum.ItemCommodityStatus.Commodity then query.commodity = true
        elseif status == Enum.ItemCommodityStatus.Item then query.commodity = false end
    end
    pending, lastError = query, nil
    nextQuery = GetTime() + 2
    local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
    if not pcall(api.SendSearchQuery, key, sorts, false) then
        fail(query, "La consulta no pudo enviarse.", true)
        return false, "La consulta no pudo enviarse.", "failed"
    end
    C_Timer.After(15, function() fail(query, "La subasta no respondió. Reintenta.") end)
    refresh()
    return true, "Consultando subasta…", "sent"
end

local function requestPage(query, requestMore, argument)
    if pending ~= query then return end
    if C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady() then
        C_Timer.After(1, function() requestPage(query, requestMore, argument) end)
    elseif not pcall(requestMore, argument) then
        fail(query, "No se recibieron todas las ofertas.")
    end
end

local function readResults(commodity, argument)
    local q = pending
    if not q or (q.commodity ~= nil and q.commodity ~= commodity) then return end
    if commodity then
        if argument ~= q.key.itemID then return end
    elseif type(argument) ~= "table" or keyID(argument) ~= q.id then
        return
    end
    local api = C_AuctionHouse
    local countRows = commodity and api.GetNumCommoditySearchResults or api.GetNumItemSearchResults
    local hasFull = commodity and api.HasFullCommoditySearchResults or api.HasFullItemSearchResults
    local rowAt = commodity and api.GetCommoditySearchResultInfo or api.GetItemSearchResultInfo
    local count = countRows(argument)
    if not hasFull(argument) then
        -- Some clients emit both ADDED and UPDATED for one page.
        if q.pageSize ~= count then
            q.pageSize = count
            local requestMore = commodity and api.RequestMoreCommoditySearchResults or api.RequestMoreItemSearchResults
            requestPage(q, requestMore, argument)
        end
        return
    end
    local minimum
    for index = 1, count do
        local row = rowAt(argument, index)
        if not row then return end
        -- Forever groups identical item auctions. Its buyout is for one, not their combined quantity.
        local price = commodity and row.unitPrice or row.buyoutAmount
        if price and price > 0 and (not minimum or price < minimum) then minimum = price end
    end
    local quotes = records(q.realm, q.house, true)
    if quotes then
        local previous = quotes[q.id]
        if previous and previous.link and quotes.links then quotes.links[previous.link] = nil end
        quotes[q.id] = { unitPrice = minimum, seenAt = now(), house = q.house, source = "auction",
            hasListings = count > 0, link = q.link }
        if q.link then
            quotes.links = quotes.links or {}
            quotes.links[q.link] = q.id
        end
    end
    pending, lastError = nil, nil
    notify(q, true)
    refresh()
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_DISABLED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED",
    "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED" }) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event, arg)
    if event == "AUCTION_HOUSE_SHOW" then
        auctionOpen = true
        currentHouse()
        refresh()
    elseif event == "AUCTION_HOUSE_CLOSED" or event == "AUCTION_HOUSE_DISABLED" then
        if pending then notify(pending, false) end
        auctionOpen, house, pending, lastError = false, nil, nil, nil
        refresh()
    else
        local ok = pcall(readResults, event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED", arg)
        if not ok and pending then fail(pending, "No se recibieron todas las ofertas.") end
    end
end)
