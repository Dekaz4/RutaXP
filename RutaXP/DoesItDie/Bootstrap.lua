-- Keep the original addon's private namespace separate from RutaXP's.
-- Its frames and slash commands have fixed names, so only one copy can run.
local _, root = ...
local function standaloneEnabled()
    if DoesItDie or (SlashCmdList and SlashCmdList.DOESITDIE) then return true end
    local loaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    if loaded then
        local ok, active = pcall(loaded, "DoesItDie")
        if ok and active then return true end
    end
    -- An enabled copy can also be later in the client's loading order.
    -- Some clients report the account default even for an absent addon.
    local info = C_AddOns and C_AddOns.GetAddOnInfo or GetAddOnInfo
    if info then
        local found, name = pcall(info, "DoesItDie")
        if not found or not name then return false end
    end
    local character = UnitName and UnitName("player")
    local ok, state
    if C_AddOns and C_AddOns.GetAddOnEnableState then
        ok, state = pcall(C_AddOns.GetAddOnEnableState, "DoesItDie", character)
    elseif GetAddOnEnableState then
        ok, state = pcall(GetAddOnEnableState, character, "DoesItDie")
    end
    return ok and type(state) == "number" and state > 0
end

if not standaloneEnabled() then root.DoesItDie = {} end
