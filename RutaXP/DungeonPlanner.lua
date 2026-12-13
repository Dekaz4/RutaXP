local _, ns = ...
local planner = {}
ns.DungeonPlanner = planner
local data, qs = ns.DungeonQuestData, ns.RestedQuestState
local model, modelGuide, lastInstance, queued

local function saved()
    local char = ns.char
    if not char then return end
    if not char.dungeonTrips then char.dungeonTrips = {finished={}, deferred={}, runs={}} end
    return char.dungeonTrips
end

local function context()
    local _, race, raceID = UnitRace("player")
    local _, class, classID = UnitClass("player")
    local faction = UnitFactionGroup("player")
    return {level=UnitLevel("player"), faction=faction, map=C_Map.GetBestMapForUnit("player"),
        race=race, raceID=raceID, class=class, classID=classID, status={},
        contact=ns:GetQuestContactNPC()}
end

local function status(ctx, id)
    if not ctx.status[id] then
        ctx.status[id] = qs.Delivered(id) and "done" or
            (qs.Active(id) and (qs.Ready(id) and "ready" or "active")) or "offered"
    end
    return ctx.status[id]
end

local function bitSet(mask, bitID)
    return not mask or mask == 0 or not bitID or bitID < 1 or math.floor(mask/2^(bitID-1)) % 2 == 1
end

local function eligible(ctx, q, id)
    if not q or q.unavailable or q.holiday or (q.faction and q.faction ~= ctx.faction)
        or (q.classToken and q.classToken ~= ctx.class) or (q.minLevel or 0) > ctx.level
        or not bitSet(q.classes, ctx.classID) then return false end
    -- Optional referrals may disappear as soon as the destination quest is taken.
    -- Only suggest an unaccepted referral during a real offer from its giver.
    if q.breadcrumbFor and (status(ctx,q.breadcrumbFor) ~= "offered" or not ctx.contact
        or not q.pickup or q.pickup.npc ~= ctx.contact or not ns:IsQuestOnOpenMenu(id,ctx.contact)) then
        return false
    end
    local skill = q.skill or (q.profession == "BLACKSMITHING" and 164) or (q.profession == "MINING" and 186)
    if skill and (not ns.GetProfessionRank or (ns:GetProfessionRank(skill) or 0) <= 0) then return false end
    for _, race in ipairs(q.unavailableRaces or {}) do
        if race == ctx.race then return false end
    end
    for _, req in ipairs(q.reputation or {}) do
        local rep = C_Reputation and C_Reputation.GetFactionDataByID and C_Reputation.GetFactionDataByID(req.faction)
        local standing = rep and rep.reaction
        if not standing and GetFactionInfoByID then standing = select(3,GetFactionInfoByID(req.faction)) end
        if not standing or standing < req.standing then return false end
    end
    if ctx.race and ctx.race:lower():find("skyborne", 1, true) then
        if not bitSet(q.raceHigh, ctx.faction == "Alliance" and 1 or 2) then return false end
    elseif not bitSet(q.races, ctx.raceID) then return false end
    for _, other in ipairs(q.excl or {}) do
        if status(ctx, math.abs(other)) ~= "offered" then return false end
    end
    return true
end

local function dungeonName(key, dungeon)
    local journal = ns.GetEmbeddedModule and ns.GetEmbeddedModule("ForeverDungeonJournal")
    if journal and journal.LocalizeDungeonName then
        local name = journal.LocalizeDungeonName(key)
        if name and name ~= "" and name ~= key then return name end
    end
    return dungeon.name or key
end

local function instance()
    if not IsInInstance or not IsInInstance() then return end
    local journal = ns.GetEmbeddedModule("ForeverDungeonJournal")
    if journal and journal.CurrentDungeon then
        local key = journal.CurrentDungeon()
        if data.dungeons[key] then return key end
    end
    if not GetInstanceInfo then return end
    local name, _, _, _, _, _, _, instanceID = GetInstanceInfo()
    local map = C_Map.GetBestMapForUnit("player")
    local possible, ambiguous
    for key, d in pairs(data.dungeons) do
        if name == key or name == d.name or (d.instanceMapID and d.instanceMapID == map) or name == dungeonName(key,d) then return key end
        if instanceID and d.instanceID == instanceID then
            if possible then ambiguous = true end
            possible = key
        end
    end
    if not ambiguous then return possible end
end

local function title(id)
    return (C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(id))
        or (data.quests[id] and data.quests[id].title) or ("Misión " .. id)
end

local function meets(ctx, requirement)
    if requirement < 0 then
        local value = status(ctx, -requirement)
        return value == "active" or value == "ready"
    end
    return status(ctx, requirement) == "done"
end

local function known(value)
    if not (issecretvalue and issecretvalue(value)) then return value end
end

local function bagCount(item)
    local countItems = C_Item and C_Item.GetItemCount or GetItemCount
    if item and countItems then return known(countItems(item, false)) end
end

local function objectiveDone(target, objective)
    local finished = objective and known(objective.finished)
    if finished == true or finished == 1 then return true end
    local have = objective and known(objective.numFulfilled)
    local need = objective and known(objective.numRequired) or target.count
    if type(have) == "number" and type(need) == "number" and need > 0 and have >= need then return true end
    local count = bagCount(target.item)
    return type(count) == "number" and count >= (target.count or 1)
end

-- A quest-wide client pin can still point at the giver or yesterday's objective.
-- Trust it for this stage only when it is on a pending objective's marked site.
local function pendingTarget(id, quest)
    local targets = quest.workObjectives
    local journal = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(id)
    local pin = ns.WorldQuestFocus.JournalPoint(id)
    local first, nearest, distance
    local completed = {}
    for _, target in ipairs(targets) do
        completed[target.index] = objectiveDone(target, journal and journal[target.index])
        if completed[target.index] and target.requiresObjective then completed[target.requiresObjective] = true end
    end
    for _, target in ipairs(targets) do
        if not completed[target.index] and (not target.requiresObjective or completed[target.requiresObjective]) then
            first = first or target
            if pin and not target.inside and not target.fixedPin then
                local p = ns:ResolveWaypointPoint(target)
                if p and p.mapID == pin.mapID then
                    local d = (p.x-pin.x)^2 + (p.y-pin.y)^2
                    if d <= .02^2 and (not distance or d < distance) then nearest,distance = target,d end
                end
            end
        end
    end
    local target = nearest or first
    local reagent = quest.workReagent
    if reagent and target then
        local count = bagCount(reagent.item)
        if type(count) == "number" and count < reagent.countPerObjective then
            for _,index in ipairs(reagent.indices) do
                if target.index == index then return reagent end
            end
        end
    end
    if nearest or (target and target.inside and pin and IsInInstance and IsInInstance()
        and pin.mapID ~= target.map and C_Map.GetBestMapForUnit("player") == pin.mapID) then return target, pin end
    return target
end

local function storyFollowup(ctx, dungeon)
    if not dungeon.followups then return end
    for i = #dungeon.followups, 1, -1 do
        local id = dungeon.followups[i]
        local state = status(ctx,id)
        if state == "done" then return dungeon.followups[i+1] end
        if state == "active" or state == "ready" then return id end
    end
    local preparation = dungeon.preparationChain
    if preparation and status(ctx,preparation[#preparation]) == "done" then return dungeon.followups[1] end
end

local function planDungeon(ctx, dungeon, inside, handinsOnly, preparing)
    local plan = {tasks={}, seen={}, members={}, held=0, done=0, applicable=0, localCount=0}
    if preparing then plan.followup = storyFollowup(ctx,dungeon) end
    for _, id in ipairs(dungeon.quests) do plan.members[id] = true end
    local function add(kind, id, point)
        local key = kind .. id
        if plan.seen[key] then return end
        plan.seen[key] = true
        local task = {kind=kind, id=id, point=point}
        plan.tasks[#plan.tasks+1] = task
        if point and (point.map or point.mapID) == ctx.map then plan.localCount = plan.localCount + 1 end
        return task
    end
    local visiting = {}
    local function visit(id)
        if visiting[id] then return end
        visiting[id] = true
        local q, state = data.quests[id], status(ctx,id)
        if not q or state == "done" then return end
        if state == "ready" then add("turnin", id, q.turnin); return end
        if state == "active" then
            if q.workObjectives then
                local target, pin = pendingTarget(id, q)
                local assemble = target and target.assemble
                if assemble and (bagCount(assemble.item) or 0) >= assemble.count then
                    target, pin = assemble, nil
                end
                local task = add(target and (target.inside and "run" or "work") or "check", id, target)
                task.authoredObjectives, task.livePoint = true, pin
            elseif q.workInside then add("run", id, q.work)
            elseif plan.members[id] then add("check", id)
            else add("work", id, q.work) end
            return
        end
        if not eligible(ctx, q, id) then return end
        local waiting = false
        for _, parent in ipairs(q.preAll or {}) do
            if not meets(ctx, parent) then
                waiting = true
                visit(math.abs(parent))
            end
        end
        local alternatives = q.pre or {}
        if #alternatives > 0 then
            local unlocked, best, bestScore
            for _, parent in ipairs(alternatives) do
                if meets(ctx, parent) then unlocked = true; break end
                local n = math.abs(parent)
                local p = data.quests[n]
                if p and eligible(ctx, p, n) then
                    local rank = (status(ctx,n) ~= "offered" and 4 or 0)
                        + (p.pickup and p.pickup.map == ctx.map and 2 or 0)
                    if not bestScore or rank > bestScore then best, bestScore = n, rank end
                end
            end
            if not unlocked then
                waiting = true
                if best then visit(best) end
            end
        end
        if waiting then add("locked",id); return end
        local pick = q.pickup
        if pick and pick.inside then add("inside", id, pick)
        elseif pick and pick.item and not pick.rewardQuest and not pick.map and not pick.mapID and
            not ((C_Item and C_Item.GetItemCount and C_Item.GetItemCount(pick.item) or 0) > 0) then
            add("itemDrop", id, pick)
        elseif pick and (pick.map or pick.mapID or pick.npc or pick.item or pick.object) then add("pickup", id, pick)
        else add("unknown", id) end
    end
    for _, id in ipairs(dungeon.quests) do
        local s = status(ctx,id)
        local quest = data.quests[id]
        if s == "done" then plan.done = plan.done + 1
        elseif quest and (not plan.followup or s == "ready" and quest.turnin and not quest.turnin.inside)
            and (s ~= "offered" or eligible(ctx,quest,id)) then
            plan.applicable = plan.applicable + 1
            if s == "active" or s == "ready" then plan.held = plan.held + 1 end
            visit(id)
        end
    end
    if plan.followup then visit(plan.followup) end
    local chain, started = {}, false
    for _,id in ipairs(dungeon.preparationChain or {}) do
        chain[id] = true
        if handinsOnly and status(ctx,id) ~= "offered" then started = true end
    end
    if plan.followup then chain[plan.followup] = true end
    if handinsOnly and not plan.followup then
        local deliveries = {}
        plan.localCount = 0
        for _,task in ipairs(plan.tasks) do
            local ongoingStory = chain[task.id] and (status(ctx,task.id) == "active" or preparing and started)
            if ongoingStory or (task.kind == "turnin" and task.point and not task.point.inside) then
                deliveries[#deliveries+1] = task
                if task.point and (task.point.map or task.point.mapID) == ctx.map then
                    plan.localCount = plan.localCount + 1
                end
            end
        end
        plan.tasks = deliveries
    end
    local function priority(t)
        local interior = t.point and t.point.inside
        t.inChain = chain[t.id]
        if preparing and t.inChain and t.kind ~= "locked" and (not inside or t.authoredObjectives and plan.members[t.id]) then
            return -1
        end
        if inside then
            if t.kind == "inside" or (t.kind == "turnin" and interior) then return 0 end
            if t.kind == "run" or t.kind == "check" then return 1 end
            return 10
        end
        if t.kind == "turnin" and not interior or t.kind == "pickup" or t.kind == "work" then return 1 end
        if t.kind == "run" or t.kind == "inside" or (t.kind == "turnin" and interior) then return 3 end
        if t.kind == "check" then return 4 end
        return 8
    end
    local player = ns:PlayerPoint()
    local function distance(t)
        if not t.point or (t.point.map or t.point.mapID) ~= ctx.map then return math.huge end
        local p = ns:ResolveWaypointPoint(t.point)
        if not p or not player or player.mapID ~= p.mapID then return math.huge end
        return (p.x-player.x)^2 + (p.y-player.y)^2
    end
    for _, t in ipairs(plan.tasks) do t.priority, t.distance = priority(t), distance(t) end
    table.sort(plan.tasks, function(a,b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        if a.distance ~= b.distance then return a.distance < b.distance end
        return a.id < b.id
    end)
    return plan
end

local function actionable(plan)
    local first = plan.tasks[1]
    return first and first.kind ~= "locked" and first.kind ~= "unknown" and first.kind ~= "itemDrop"
end

local function inLevelRange(ctx, dungeon)
    return ctx.level >= (dungeon.minLevel or 1) and ctx.level <= (dungeon.maxLevel or 60)
end

local function interiorQuest(q)
    if not q or q.breadcrumbFor then return false end
    if q.workInside or (q.pickup and q.pickup.inside) or (q.turnin and q.turnin.inside) then return true end
    for _, target in ipairs(q.workObjectives or {}) do
        if target.inside then return true end
    end
    return false
end

local function countsForRun(q)
    if not q or q.breadcrumbFor then return false end
    if interiorQuest(q) then return true end
    -- Older catalogues omit inside flags. Keep their live, unfinished
    -- objectives, but never infer a visit from a documented outdoor errand.
    return not q.work and not q.workObjectives and (not q.pickup or q.pickup.inside == nil)
        and (not q.turnin or q.turnin.inside == nil)
end

local function runComplete(ctx, run)
    if not run then return false end
    local completed = false
    for id in pairs(run) do
        local q = data.quests[id]
        if countsForRun(q) then
            local s = status(ctx,id)
            if s == "active" then return false end
            -- An abandoned objective neither blocks nor proves completion.
            if s == "ready" or s == "done" then completed = true end
        end
    end
    return completed
end

local function finishedVisit(ctx, dungeon, finished, run)
    if not finished then return false end
    -- Older saves sometimes contain only outdoor referrals. Preserve
    -- explicit completions without a run, including the Maraudon story.
    if run and next(run) then
        local evidence = false
        for id in pairs(run) do
            if countsForRun(data.quests[id]) then evidence = true; break end
        end
        if not evidence then return false end
    end
    -- A new interior quest can reopen preparation, even on an older save.
    for _, id in ipairs(dungeon.quests) do
        if interiorQuest(data.quests[id]) and status(ctx,id) == "active" then return false end
    end
    return true
end

local function observeRun(trips, key, ctx, inside)
    if not key then return end
    local dungeon, run = data.dungeons[key], trips.runs[key]
    if not dungeon then return end
    for _, id in ipairs(dungeon.quests) do
        local s = status(ctx,id)
        local q = data.quests[id]
        -- Outdoor referrals and unrelated deliveries already ready on entry
        -- cannot establish that the party did anything in this wing.
        if inside and countsForRun(q) and (s == "active" or s == "ready" and interiorQuest(q)) then
            if not run then run = {}; trips.runs[key] = run end
            run[id] = true
        end
    end
    -- Leave inside pickups visible while still in the run. On leaving, the
    -- character only needs hand-ins. This also survives logout in an instance.
    if not inside and runComplete(ctx,run) then trips.finished[key] = true end
end

local verbs = {pickup="Recoge", inside="Recoge dentro", work="Completa la previa",check="Consulta el objetivo en tu diario",
    itemDrop="Acepta si consigues el objeto",
    run="Completa dentro", turnin="Entrega", locked="Después de la previa", unknown="Inicio por confirmar"}
local questActions={pickup="accept",inside="accept",itemDrop="accept",work="complete",run="complete",turnin="turnin"}
local function line(task)
    task.questTitle = task.questTitle or title(task.id)
    return verbs[task.kind] .. " · " .. task.questTitle
end

local function rebuild(activeGuide)
    local trips = saved()
    if not trips then return {rows={}} end
    local ctx, here = context(), instance()
    if trips.followingShendralas and status(ctx,93609) == "done" then
        trips.followingShendralas = nil
        trips.finished.Maraudon = true
        if trips.selected == "Maraudon" then
            trips.selected, trips.directDungeon = nil,nil
            trips.deferred.Maraudon = true
        end
    end
    observeRun(trips, here, ctx, true)
    if lastInstance and lastInstance ~= here then observeRun(trips, lastInstance, ctx, false) end
    if not here then
        for key in pairs(trips.runs) do
            if not trips.finished[key] then observeRun(trips, key, ctx, false) end
        end
    end
    lastInstance = here
    local directKey = trips.directDungeon
    if directKey then
        local destination = data.dungeons[directKey]
        if here == directKey or not destination or not destination.entrance then
            trips.directDungeon = nil
        elseif not here then
            local name = dungeonName(directKey,destination)
            local outside = not (IsInInstance and IsInInstance())
            local hint = (outside and "Ve a la entrada de " or "Sal de la instancia para continuar hacia ") .. name
            return {detour=true, key=directKey, heading=name, hint=hint, point=outside and destination.entrance or nil,
                rows={{text=hint},{text="Retomar las previas",action="resumePrep",dungeon=directKey},
                    {text="Seguir con la ruta de mundo abierto",action="later",dungeon=directKey}}}
        end
    end
    local repeatKey = trips.repeatDungeon
    local repeatData = repeatKey and data.dungeons[repeatKey]
    local chosen, best, score
    for key,d in pairs(data.dungeons) do
        local nearby = d.entrance and (d.entrance.map or d.entrance.mapID) == ctx.map
        local requested = key == trips.selected or key == here or key == repeatKey
        if requested or (not trips.deferred[key] and inLevelRange(ctx,d)) then
            local finished = finishedVisit(ctx, d, trips.finished[key], trips.runs[key])
            local plan = planDungeon(ctx,d,key == here,finished and key ~= repeatKey,key == trips.selected)
            if actionable(plan) and (requested or nearby or plan.localCount > 0 or plan.held > 0) then
                local rank = (key == here and 10000 or key == repeatKey and 8000 or key == trips.selected and 5000 or 0)
                    + plan.held*20 + math.min(10,plan.localCount)*2 + (nearby and 8 or 0)
                if not score or rank > score or (rank == score and key < chosen) then chosen,best,score = key,plan,rank end
            end
        end
    end
    if repeatData and chosen ~= repeatKey and (not here or here == repeatKey) then
        local hint = here == repeatKey and "Visita libre en curso" or "Ve a la entrada de la mazmorra"
        return {detour=true, key=repeatKey, heading=dungeonName(repeatKey,repeatData), hint=hint,
            point=here ~= repeatKey and repeatData.entrance or nil,
            rows={{text=hint},{text="Volver a la ruta de mundo abierto",action="later",dungeon=repeatKey}}}
    end
    if trips.selected and chosen ~= trips.selected and (not here or trips.finished[trips.selected]) then trips.selected = nil end
    local out = {rows={}, key=chosen, plan=best}
    local function row(text, action)
        local entry={text=text, action=action, dungeon=chosen}
        out.rows[#out.rows+1] = entry
        return entry
    end
    local task, dungeon = best and best.tasks[1], data.dungeons[chosen]
    local defer = chosen and trips.deferred[chosen]
    local focusedQuest, focusedMatch
    local autoVisit
    if not activeGuide then
        if not here and not (ns.DuoAuto and ns.DuoAuto:GetSharedView()) then
            focusedQuest, focusedMatch = ns.WorldQuestFocus.Current()
        end
        if task and task.kind == "run" and best.held > 0 then
            autoVisit = IsInGroup and IsInGroup() and GetNumGroupMembers and GetNumGroupMembers() >= 5
                and dungeon.entrance and (dungeon.entrance.map or dungeon.entrance.mapID) == ctx.map
        elseif task and task.kind == "pickup" and task.distance < .0009 and not focusedQuest then
            local traveling = (ns.GetGuideTravel and ns:GetGuideTravel()) or
                (not ns.navigationActivity and ns.GetDestinationTravelView and ns:GetDestinationTravelView())
            -- After a hand-in the Razorfen catalog can recommend the same
            -- outdoor story. Only an explicit preparation takes over the arrow.
            local followup = storyFollowup(ctx,data.dungeons.Maraudon or {})
            autoVisit = not traveling and task.id ~= followup
        end
    end
    out.detour = chosen and not defer and (chosen == trips.selected or chosen == repeatKey or chosen == here or autoVisit)
    if chosen then
        local name = dungeonName(chosen,dungeon)
        if out.detour then
            if best.followup and chosen == trips.selected then trips.followingShendralas = true end
            local inside = chosen == here
            local enter = not inside and (task.kind == "run" or task.kind == "inside" or
                (task.kind == "turnin" and task.point and task.point.inside))
            out.heading = best.followup and "Historia de Shen'dralas" or name
            out.hint = enter and ("Ve a la entrada de " .. name) or line(task)
            out.point = enter and dungeon.entrance or task.point
            if task.authoredObjectives then
                out.authoredWork = true
                local destination = task.point
                out.workKey = "work:" .. task.id .. ":" .. (destination and (destination.index or destination.item) or "waiting")
                    .. (inside and ":in" or ":out")
                if destination and not enter then
                    out.hint = destination.name or out.hint
                    out.point = task.livePoint or destination
                    if inside and destination.inside then out.point = task.livePoint end
                end
            end
            if chosen == "Maraudon" and not best.followup and not enter and not (IsInInstance and IsInInstance())
                and (not trips.finished[chosen] or task.inChain) and IsInGroup and IsInGroup() then
                out.canGoDirect = true
                row("Ir directo a " .. name, "entrance")
            end
            if inside and task.kind ~= "inside" and task.kind ~= "run" and not (task.point and task.point.inside) then
                out.point = nil
                if task.point then
                    if task.kind == "turnin" then out.hint = "Sal de la mazmorra para continuar las entregas"
                    elseif task.authoredObjectives then
                        out.hint = "Sal de " .. name .. " · " .. out.hint
                        row(out.hint)
                    elseif task.kind == "work" or task.kind == "pickup" then
                        out.hint = "Fuera de la mazmorra · " .. line(task)
                    end
                end
            elseif enter then row(out.hint)
            elseif not task.authoredObjectives and (task.kind == "work" or task.kind == "check")
                and not (task.inChain and task.point) then
                out.questPoint = task.id
            end
            for _, t in ipairs(best.tasks) do
                local p=t.point
                local entry=row(line(t) .. ((p and p.name) and (" · " .. p.name) or ""))
                entry.questID,entry.questTitle,entry.questAction=t.id,t.questTitle,questActions[t.kind]
                entry.status=t.kind=="locked" and "blocked" or status(ctx,t.id)
                entry.isCurrent=t==task
                if p then
                    if p.npc then entry.npcName=p.name
                    elseif p.object then entry.objectName=p.name
                    elseif p.item then entry.itemName=p.name end
                end
            end
            row("Seguir con la ruta de mundo abierto", "later")
        else
            local prefix = trips.finished[chosen] and task.kind == "turnin" and "Entregas pendientes" or "Preparar mazmorra"
            row(prefix .. " · " .. name, "prepare")
        end
    end
    if not out.detour and focusedQuest then
        out.detour, out.world, out.match = true,focusedQuest,focusedMatch
        out.heading = title(focusedQuest)
        local ready=qs.Ready(focusedQuest)
        local goal=focusedMatch and focusedMatch.goal
        local action=ready and "turnin" or (goal and (goal.t or goal.action)) or "complete"
        out.hint = ready and "Entrega la misión" or "Continúa el objetivo de tu diario"
        table.insert(out.rows,1,{text=out.hint .. " · " .. out.heading,questID=focusedQuest,questTitle=out.heading,
            questAction=action,status=ready and "ready" or "active",isCurrent=true,goal=goal})
        local objectives=not ready and C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(focusedQuest) or {}
        local nextRow=2
        for i,obj in ipairs(objectives) do
            if obj.text and not obj.finished then
                local matching=goal and (goal.oi or goal.objectiveIndex or goal.objective)==i and goal or nil
                table.insert(out.rows,nextRow,{text=obj.text,questID=focusedQuest,questTitle=out.heading,
                    questAction=matching and (matching.t or matching.action) or "complete",goal=matching,
                    status="active",questObjectives=objectives,objectiveIndex=i})
                nextRow=nextRow+1
            end
        end
        row("Dejar de seguir esta misión", "world")
    end
    return out
end

local function current()
    local guide = ns.WorldQuestFocus.ActiveGuide()
    if not model or guide ~= modelGuide then
        model, modelGuide = rebuild(guide), guide
    end
    return model
end
function planner:Rows() return current().rows end
function planner:IsDetouring() return current().detour end
function planner:Heading() local m=current(); return m.heading, m.hint end
function planner:Hint() return current().hint end
function planner:RouteKey()
    local m = current()
    if m.detour then return m.world or (tostring(m.key)..":"..tostring(m.workKey or m.questPoint or m.hint)) end
end
function planner:RoutePoint()
    local m = current()
    if not m.detour then return end
    local p
    if m.world then p = ns.WorldQuestFocus.Point(m.world,m.match)
    elseif m.questPoint then
        local match = ns.WorldQuestFocus.Match(m.questPoint,ns:GetCurrent(),C_Map.GetBestMapForUnit("player"))
        p = ns.WorldQuestFocus.Point(m.questPoint, match)
        if not p and m.point then p = ns:ResolveWaypointPoint(m.point) end
    elseif m.point then p = ns:ResolveWaypointPoint(m.point) end
    if p and ns.RouteDestination then
        return ns:RouteDestination(p, self:RouteKey(), "activity")
    end
    return p
end
function planner:Waypoint()
    local p,view = self:RoutePoint()
    return p and p.mapID,p and p.x,p and p.y,view and view.shortText or current().hint,view
end
function planner:TravelView()
    local _,view = self:RoutePoint()
    return view
end

function planner:Changed()
    model = nil
    if queued or not ns.initialized then return end
    local function refresh()
        queued = nil
        if ns.GuideJourney and ns.GuideJourney:Available() then ns.GuideJourney:Refresh()
        elseif ns.window then ns:RefreshUI() end
        if ns.DungeonPreparationUI then ns.DungeonPreparationUI:RefreshIfShown() end
    end
    if C_Timer and C_Timer.After then queued=true; C_Timer.After(0,refresh) else refresh() end
end

function planner:Click(entry)
    local m, trips = current(), saved()
    if not trips then return end
    if entry.action == "prepare" and m.key == entry.dungeon then
        return self:StartPreparation(m.key)
    elseif entry.action == "entrance" and m.canGoDirect and m.key == entry.dungeon and IsInGroup() then
        trips.selected, trips.directDungeon = m.key, m.key
    elseif entry.action == "resumePrep" and trips.directDungeon == entry.dungeon and m.key == entry.dungeon then
        trips.directDungeon = nil
    elseif entry.action == "later" and m.key == entry.dungeon then
        trips.followingShendralas = nil
        trips.deferred[m.key] = true
        trips.lastDeferred = m.key
        trips.selected = nil
        trips.directDungeon = nil
        trips.repeatDungeon = nil
    elseif entry.action == "world" and m.world then ns.WorldQuestFocus.Clear(m.world)
    else return end
    self:Changed()
end

function planner:Wants(action,id)
    local m = current()
    if not m.plan or not m.detour or m.world then return false end
    for _, t in ipairs(m.plan.tasks) do
        if t.id == id and ((action == "turnin" and t.kind == "turnin") or (action == "accept" and
            (t.kind == "pickup" or t.kind == "inside"))) then return true end
    end
    return false
end

-- The picker may be opened while the character is following an unrelated guide.
-- Examine live quests without changing the selection, deferrals or visit history.
local emptyTrips = {finished={},deferred={},runs={}}

local function preparationPlan(key, dungeon, ctx, here, trips, manual)
    local inside = here == key
    local run = trips.runs[key]
    local finished = finishedVisit(ctx,dungeon,trips.finished[key] or (not inside and runComplete(ctx,run)),run)
    if not (manual or inside or finished or trips.selected == key or trips.deferred[key] or inLevelRange(ctx,dungeon)) then return end
    local resumeStory = trips.deferred[key] and storyFollowup(ctx,dungeon)
    return planDungeon(ctx,dungeon,inside,finished,manual or trips.selected == key or resumeStory), not not finished
end

local function unavailableReason(ctx, dungeon, plan, finished)
    if finished then return "Ya has completado la visita y no te quedan entregas pendientes." end
    local task = plan.tasks[1]
    if task then
        if task.kind == "locked" then return "Tienes misiones previas pendientes para acceder a estos objetivos." end
        if task.kind == "itemDrop" then return "Primero necesitas el objeto que empieza la misión." end
        return "La guía todavía no conoce el inicio de estas misiones."
    end
    local factionMatch = false
    for _, id in ipairs(dungeon.quests) do
        local q = data.quests[id]
        if not q or not q.faction or q.faction == ctx.faction then factionMatch = true; break end
    end
    if #dungeon.quests > 0 and not factionMatch then return "Esta guía no tiene misiones para tu facción." end
    if plan.done > 0 then return "Ya has entregado misiones aquí. Ahora mismo no tienes otras que preparar." end
    if ctx.level < (dungeon.minLevel or 1) then return "Todavía no tienes misiones disponibles para tu nivel." end
    return "Ahora mismo tu personaje no tiene misiones disponibles en esta mazmorra."
end

local function preparationOptions(catalog)
    local options = {}
    if not ns.char then return options end
    local ctx, here, trips = context(), instance(), ns.char.dungeonTrips or emptyTrips
    for key,dungeon in pairs(data.dungeons) do
        local plan,finished = preparationPlan(key,dungeon,ctx,here,trips,catalog)
        local available = plan and not not actionable(plan)
        if plan and (available or catalog) then
            local deferred = not not trips.deferred[key]
            local entry = {key=key, name=dungeonName(key,dungeon), minLevel=dungeon.minLevel or 1,
                maxLevel=dungeon.maxLevel or 60, tasks={}, available=available, deferred=deferred, finished=finished}
            entry.priority = trips.selected == key and 4 or (deferred and trips.lastDeferred == key) and 3
                or here == key and 2 or deferred and 1 or 0
            local door = dungeon.entrance
            local nearby = door and (door.map or door.mapID) == ctx.map
            entry.relevance = plan.held*20 + math.min(10,plan.localCount)*2 + (nearby and 8 or 0)
            if available then
                for _,task in ipairs(plan.tasks) do
                    local place = task.point and task.point.name
                    entry.tasks[#entry.tasks+1] = line(task) .. (place and (" · " .. place) or "")
                end
            else
                entry.reason = unavailableReason(ctx,dungeon,plan,finished)
            end
            options[#options+1] = entry
        end
    end
    table.sort(options,function(a,b)
        if catalog then
            if a.available ~= b.available then return a.available end
            if a.minLevel ~= b.minLevel then return a.minLevel < b.minLevel end
            if a.name ~= b.name then return a.name < b.name end
            return a.key < b.key
        end
        if a.priority ~= b.priority then return a.priority > b.priority end
        if a.relevance ~= b.relevance then return a.relevance > b.relevance end
        return a.key < b.key
    end)
    return options
end

-- Browsing a different level bracket is an explicit choice. Individual quest
-- requirements and completed visits still apply when the player confirms.
function planner:CatalogOptions() return preparationOptions(true) end
function planner:PreparationOptions() return preparationOptions(false) end

function planner:StartPreparation(key)
    local dungeon = data.dungeons[key]
    if not ns.char or not dungeon then return false end
    local plan = preparationPlan(key,dungeon,context(),instance(),ns.char.dungeonTrips or emptyTrips,true)
    if not actionable(plan) then return false end
    local trips = saved()
    trips.selected, trips.repeatDungeon, trips.directDungeon = key,nil,nil
    trips.followingShendralas = plan.followup and true or nil
    trips.deferred[key] = nil
    if trips.lastDeferred == key then trips.lastDeferred = nil end
    self:Changed()
    return true
end

function planner:Resume()
    local first = self:PreparationOptions()[1]
    if first then return self:StartPreparation(first.key) end
    ns:Print("No tienes una preparación de mazmorra pendiente.")
    return false
end

function planner:Repeat(name)
    local trips = saved()
    if not trips then return false end
    for key, d in pairs(data.dungeons) do
        if key:lower() == name:lower() or (d.name and d.name:lower() == name:lower()) or dungeonName(key,d):lower() == name:lower() then
            trips.repeatDungeon = key
            trips.directDungeon = nil
            trips.followingShendralas = nil
            trips.deferred[key] = nil
            self:Changed()
            return true
        end
    end
    ns:Print("Usa /rutaxp repetir seguido del nombre de la mazmorra que aparece en el diario.")
    return false
end

local driver = CreateFrame("Frame")
for _, e in ipairs({"PLAYER_LOGIN","PLAYER_ENTERING_WORLD","ZONE_CHANGED_NEW_AREA","QUEST_LOG_UPDATE","BAG_UPDATE_DELAYED",
    "QUEST_ACCEPTED","QUEST_TURNED_IN","QUEST_REMOVED","QUEST_WATCH_UPDATE","PLAYER_LEVEL_UP",
    "GROUP_ROSTER_UPDATE","SUPER_TRACKING_CHANGED","GOSSIP_SHOW","QUEST_GREETING","QUEST_DETAIL",
    "GOSSIP_CLOSED","QUEST_FINISHED","SKILL_LINES_CHANGED"}) do pcall(driver.RegisterEvent,driver,e) end
driver:SetScript("OnEvent",function(_,event)
    if event == "BAG_UPDATE_DELAYED" and not (model and model.authoredWork) then return end
    if ns.char and (event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE") then ns.WorldQuestFocus.Observe() end
    if ns.char and event == "SUPER_TRACKING_CHANGED" then ns.WorldQuestFocus.TrackingChanged() end
    planner:Changed()
end)

-- Walking to another questgiver can change the best pickup without producing
-- a zone or quest event. Re-evaluate only after appreciable movement.
local elapsed, lastPosition = 0, nil
driver:SetScript("OnUpdate",function(_,dt)
    elapsed = elapsed + dt
    if elapsed < 3 or not ns.char then return end
    elapsed = 0
    local p = ns:PlayerPoint()
    if not p then return end
    if not lastPosition or p.mapID ~= lastPosition.mapID or
        (p.x-lastPosition.x)^2 + (p.y-lastPosition.y)^2 > .0004 then
        lastPosition = p
        planner:Changed()
    end
end)
