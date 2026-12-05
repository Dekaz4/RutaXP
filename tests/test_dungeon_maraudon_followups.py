"""The chosen pylon story can finish in the open world after a Maraudon run."""
import unittest

import test_dungeon_planner as fixture


class MaraudonFollowups(unittest.TestCase):
    def setUp(self):
        self.host = fixture.DungeonPlannerTests()
        self.host.setUp()
        self.lua = self.host.run_lua
        self.lua("""
            w.level=45; w.map=2652; w.x=.699; w.y=.721
            w.items={}; C_Item={GetItemCount=function(id) return w.items[id] or 0 end}
            local guide={id="outdoor",title="Ruta",steps={{title="Pausa",goals={{t="note"}}}}}
            assert(ns:RegisterGuide(guide)); ns.char.activeGuide="outdoor"
            w.done[93404]=true
            ns.char.dungeonTrips={finished={Maraudon=true},deferred={},runs={}}
            function deliver(id)
                w.active[id],w.ready[id],w.done[id]=nil,nil,true
                fire("QUEST_TURNED_IN",id)
            end
        """)
        self.host.login()

    def test_explicit_followup_preserves_other_turnins_and_finishes_at_mithera(self):
        self.lua("""
            local p=ns.DungeonPlanner
            assert(not p:IsDetouring())
            w.active[7028]=true; w.ready[7028]=true; w.group=true; update()
            assert(p:StartPreparation("Maraudon")); assert(p:Wants("accept",93601))
            assert(p:Wants("turnin",7028))
            assert(not contains("Ir directo") and ns.char.dungeonTrips.finished.Maraudon)
            checkPoint(2652,.699,.721)
            w.active[93601]=true; update(); checkPoint(2652,.726,.314)
            deliver(93601); assert(p:Wants("accept",93604))
            w.active[93604]=true; w.waypoints[93604]={1413,.50,.92}; update()
            checkPoint(1413,.491,.933); assert(contains("fuera de la Zahúrda"))
            w.ready[93604]=true; update(); checkPoint(2652,.726,.314)
            deliver(93604); assert(p:Wants("accept",93606))
            w.active[93606]=true; w.items[260237]=1; update(); checkPoint(2652,.672,.608)
            w.items[260245]=5; fire("BAG_UPDATE_DELAYED")
            assert(contains("Usa las cinco flores") and p:Waypoint()==nil)
            w.ready[93606]=true; update(); checkPoint(2652,.581,.148)
            deliver(93606); w.items[260247]=1; update()
            assert(p:Wants("accept",93609) and contains("Abre en tus bolsas"))
            w.active[93609]=true; w.ready[93609]=true; update(); checkPoint(2652,.528,.76)
            deliver(93609)
            assert(not p:IsDetouring() and not ns.char.dungeonTrips.selected)
            assert(ns.char.activeGuide=="outdoor" and ns.char.dungeonTrips.finished.Maraudon)
        """)

    def test_unrelated_handin_and_paused_story_do_not_capture_the_compass(self):
        self.lua("""
            local p=ns.DungeonPlanner
            ns.char.activeGuide=nil; update()
            assert(not p:IsDetouring())
            assert(p:StartPreparation("Maraudon")); click("later")
            w.active[93601]=true; update(); assert(not p:IsDetouring())
            assert(ns.char.dungeonTrips.deferred.Maraudon)
            local canResume=false
            for _,entry in ipairs(p:PreparationOptions()) do
                if entry.key=="Maraudon" then canResume=entry.available end
            end
            assert(canResume)
        """)
        self.host.login()
        self.lua("""
            local p=ns.DungeonPlanner
            assert(not p:IsDetouring()); assert(p:StartPreparation("Maraudon"))
            checkPoint(2652,.726,.314)
        """)

    def test_selected_preparation_flows_into_the_story_at_the_tree(self):
        self.lua("""
            local p=ns.DungeonPlanner
            w.done[93404]=nil; w.active[93404]=true; w.ready[93404]=true; w.group=true
            update(); assert(p:StartPreparation("Maraudon"))
            assert(p:Wants("turnin",93404)); checkPoint(2652,.699,.721)
            deliver(93404); assert(p:Wants("accept",93601)); checkPoint(2652,.699,.721)
            assert(not contains("Ir directo") and ns.char.dungeonTrips.followingShendralas)
        """)
