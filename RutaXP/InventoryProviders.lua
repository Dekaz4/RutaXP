local _, ns = ...

local function safeCall(func, ...)
    if type(func) ~= "function" then return nil end
    local ok, first, second = pcall(func, ...)
    if ok and not (issecretvalue and (issecretvalue(first) or issecretvalue(second))) then
        return first, second
    end
end

local function factionForPlayer()
    local faction = safeCall(UnitFactionGroup, "player")
    if faction == "Alliance" or faction == "Horde" then return faction end
end

local regionNames = { us = true, eu = true, kr = true, tw = true, cn = true }
local regionByID = { "us", "kr", "eu", "tw", "cn" }

local function regionName(value)
    local name = type(value) == "string" and value:lower()
    return regionNames[name] and name or nil
end

local function marketRegion()
    return regionName(safeCall(GetCurrentRegionName))
        or regionName(safeCall(C_CVar and C_CVar.GetCVar, "portal"))
        or regionByID[safeCall(GetCurrentRegion)]
end

function ns:GetInventoryForeverMarket()
    if WOW_PROJECT_ID ~= (WOW_PROJECT_CAMELOT or 18) then return nil end
    local region, faction = marketRegion(), factionForPlayer()
    local rules = Enum and Enum.GameRule
    local active = C_GameRules and C_GameRules.IsGameRuleActive
    if not (region and faction and rules and active) then return nil end
    if not (rules.RPRuleset and rules.PvPRuleset and rules.HardcoreRuleset) then return nil end
    local hardcore = safeCall(active, rules.HardcoreRuleset)
    local rp = safeCall(active, rules.RPRuleset)
    local pvp = safeCall(active, rules.PvPRuleset)
    if type(hardcore) ~= "boolean" or type(rp) ~= "boolean" or type(pvp) ~= "boolean" then return nil end
    local ruleset = "normal"
    if hardcore then ruleset = "hardcore"
    elseif rp and pvp then ruleset = "rppvp"
    elseif rp then ruleset = "rp"
    elseif pvp then ruleset = "pvp" end
    return region, ruleset, faction:lower()
end

local function whole(value, minimum)
    return type(value) == "number" and value >= minimum and value < math.huge and value == math.floor(value)
end

local function itemIdentity(value, key)
    if type(value) ~= "string" and type(value) ~= "number" then return nil end
    local fields = type(value) == "string" and value:match("item:([%d:%-]+)")
    local id = tonumber(value) or (fields and tonumber(fields:match("^%d+")))
    if not whole(id, 1) or (key and (key.itemID ~= id or (key.battlePetSpeciesID or 0) ~= 0)) then return nil end
    local suffix = fields and tonumber(fields:match("^%d+:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:([%-]?%d+)")) or 0
    local variant = suffix ~= 0 or (key and (key.itemSuffix or 0) ~= 0)
    local name = type(value) == "string" and value:match("|h%[(.-)%]|h")
    local base = name and safeCall(C_Item and C_Item.GetItemInfo or GetItemInfo, id)
    if name and not base then return nil end
    -- Some Forever links carry the random ending only in their localized display name.
    if base and name ~= base then variant = true end
    return id, variant, name, base
end

-- Both downloaded price tables and AHledger aggregate by item ID.
function ns:IsInventoryBaseMarketItem(value, key)
    local id, variant = itemIdentity(value, key)
    return id ~= nil and not variant
end

local function ledgerQuote(id, house)
    local api = AHledgerAPI
    if not (api and api.GetPrice) then return nil end
    local region, ruleset, faction = ns:GetInventoryForeverMarket()
    if not region or faction ~= house:lower() then return nil end
    local market = table.concat({ "forever", ruleset, faction, region }, "/")
    -- Ask explicitly: AHledger lets the user pin a different market in its own UI.
    local row = safeCall(api.GetPrice, id, market)
    if type(row) ~= "table" or row.itemID ~= id or row.market ~= market
        or not whole(row.median, 1) or not whole(row.updated, 1) then return nil end
    local now = safeCall(GetServerTime or time)
    if now and row.updated > now + 300 then return nil end
    return {
        unitPrice = row.median, source = "AHledger", kind = "median", house = house, market = market,
        seenAt = row.updated, reference = true, snapshot = row.snapshot == true, baseOnly = true,
        credit = "Prices from AHledger (ahledger.com)",
    }
end

function ns:GetInventoryProviderQuote(value, key, house)
    if WOW_PROJECT_ID ~= (WOW_PROJECT_CAMELOT or 18) or not house or house ~= factionForPlayer() then return nil end
    local id, variant, name, base = itemIdentity(value, key)
    if not id then return nil end
    local ledger = not variant and ledgerQuote(id, house) or nil
    local aux = AuxForeverAPI
    if not (aux and safeCall(aux.IsReady)) then return ledger end
    -- auxForever distinguishes random gear through the full link and the loaded base name.
    -- Without a matching stem its price lookup silently addresses the plain item.
    if variant and (not base or not name or #name <= #base or name:sub(1, #base):lower() ~= base:lower()) then return nil end
    local price, age = safeCall(aux.GetLatestPrice, value)
    if not whole(price, 1) or not whole(age, 0) then return ledger end
    -- Day-only ages are not precise enough to displace a quote from the same day.
    local now = safeCall(GetServerTime or time)
    if ledger and (not now or now - ledger.seenAt < (age + 1) * 86400) then return ledger end
    return {
        unitPrice = price, source = "auxForever", kind = "estimate", house = house,
        ageDays = age, reference = true, baseOnly = not variant,
    }
end
