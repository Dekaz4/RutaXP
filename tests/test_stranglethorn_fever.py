"""Unbagwa's repeatable exchange is paid directly while Fin's quest is carried."""

import unittest

from test_access_navigation import WORLD_STUBS
from test_quest_engine import ADDON, QuestEngineHost


class FeverHost(QuestEngineHost):
    def new_namespace(self):
        self.lua.execute("""
            TEST.frames = {}
            local create = TEST.createFrame or CreateFrame
            TEST.createFrame = create
            function CreateFrame(...)
                local frame = create(...)
                table.insert(TEST.frames, frame)
                return frame
            end
            function BagsChanged()
                for _, frame in ipairs(TEST.frames) do
                    if frame.events.BAG_UPDATE_DELAYED then
                        frame.scripts.OnEvent(frame, "BAG_UPDATE_DELAYED")
                    end
                end
            end
        """)
        return super().new_namespace()


class StranglethornFeverTests(unittest.TestCase):
    def host(self, faction="alliance", cursor=26, fangs=0, **journal):
        h = FeverHost(catalog=True)
        h.state.level, h.state.faction = 45, faction.capitalize()
        h.state.mapID, h.state.x, h.state.y = 1434, .32, .67
        h.lua.execute("""
            TEST.bags = {}
            TEST.now = 1800000000
            function GetServerTime() return TEST.now end
            function GetItemCount(id, bank)
                assert(bank == false)
                return TEST.bags[id] or 0
            end
        """)
        h.state.bags[2799] = fangs
        h.quest(348, **(journal or {"onQuest": True}))
        h.quest(606, delivered=True)  # Independent giblet objective on the same visit.
        key = f"forever/{faction}/40-50/01-stranglethorn-vale"
        h.globals.RutaXPCharDB = h.table({"activeGuide": key, "seen": True, "progress": {
            key: {"cursor": cursor, "placed": True, "confirmed": {}, "skipped": {"other": True}}}})
        h.initialize()
        h.globals.ACCESS_NS = h.ns
        h.lua.execute(WORLD_STUBS)
        h.load((ADDON / "Navigation.lua").read_text(encoding="utf-8-sig"), "RutaXP", h.ns)
        h.ns.UpdateNavigation = None  # Exercise the resolved arrow destination without drawing the frame.
        return h

    def active(self, h):
        goal, _, status, _ = h.active()
        self.assertEqual(status, "active")
        return goal

    def arrow(self, h):
        _, step, _ = h.call("GetCurrent")
        return h.call("GetStepWaypoint", step)

    def test_map_and_automatic_arrow_follow_the_parent_even_beside_another_hand_in(self):
        h = self.host(cursor=27, fangs=9)
        for module in ("LocalCircuit.lua", "MapQuests.lua"):
            h.load((ADDON / module).read_text(encoding="utf-8-sig"), "RutaXP", h.ns)
        h.ns.char.auto = True
        h.state.x, h.state.y = .2778, .7707
        h.quest(607, onQuest=True, complete=True)  # Separate hand-in at this spot in Booty Bay.
        h.quest(349, delivered=True)
        for stage, item, npc in (("fangs", 2799, None), ("exchange", 2799, 1449), ("encounter", 2797, None)):
            with self.subTest(stage=stage):
                if stage == "exchange":
                    h.state.bags[2799] = 10
                    h.globals.BagsChanged()
                elif stage == "encounter":
                    h.state.bags[2799] = 0
                    h.fire("QUEST_TURNED_IN", 349)
                arrow = self.arrow(h)
                self.assertEqual((arrow.goal.item, arrow.goal.npc), (item, npc))
                points = list(h.call("GetMapQuestPoints", 1434).values())
                self.assertTrue(any(p.questID == 607 and p.category == "turnin" for p in points))
                self.assertFalse(any(p.questID == 349 for p in points))
                parent = [p for p in points if p.questID == 348]
                self.assertEqual(len(parent), 1)
                self.assertEqual(parent[0].category, "objective")
                self.assertAlmostEqual(parent[0].x, arrow.x)
                self.assertAlmostEqual(parent[0].y, arrow.y)

    def test_shared_name_does_not_send_player_to_accept_a_second_quest(self):
        for side, cursor in (("alliance", 26), ("horde", 10), ("horde", 11)):
            with self.subTest(side=side, cursor=cursor):
                h = self.host(side, cursor)
                h.quest(349, delivered=True, title="La fiebre de Tuercespina",
                        objectives=[{"text": "Colmillo de gorila: 0/10", "finished": False}])
                for count in (0, 9, 10):
                    h.state.bags[2799] = count
                    h.globals.BagsChanged()
                    goal = self.active(h)
                    self.assertEqual((goal.t, goal.quest), ("collect" if count < 10 else "turnin", 349))
                    self.assertFalse(h.call("WantsQuest", "accept", 349))
                    self.assertEqual(h.call("WantsQuest", "turnin", 349), count == 10)
                    point = self.arrow(h)
                    self.assertEqual(point.mapID, 1434)
                    self.assertEqual(point.goal.item if count < 10 else point.goal.npc, 2799 if count < 10 else 1449)
                    if count < 10:
                        _, step, state = h.call("GetCurrent")
                        result = h.call("GetStepGoalItems", step, state)
                        rows = result[0] if isinstance(result, tuple) else result
                        row = next(row for row in rows.values() if row.isCurrent)
                        self.assertIn(f"{count}/10", row.subtitle)
                        self.assertEqual(row.questObjectives[1].numFulfilled, count)
                        self.assertNotIn("Acepta", row.title)
                    else:
                        self.assertAlmostEqual(point.x, goal.x / 100, places=4)
                        self.assertAlmostEqual(point.y, goal.y / 100, places=4)

    def test_saved_ritual_step_recovers_fangs_then_waits_for_payment(self):
        for side, cursor in (("alliance", 27), ("horde", 12)):
            with self.subTest(side=side):
                h = self.host(side, cursor, 9)
                self.assertEqual(self.active(h).item, 2799)
                self.assertEqual(self.arrow(h).goal.t, "collect")
                h.state.bags[2799] = 10
                h.call("Sync")
                self.assertEqual(self.active(h).npc, 1449)
                self.assertTrue(h.call("WantsQuest", "turnin", 349))
                h.lua.execute("""
                    C_GossipInfo = {
                        GetActiveQuests = function() return {} end,
                        GetAvailableQuests = function() return {{questID=348}, {questID=349}} end,
                        SelectAvailableQuest = function(q) TEST.selected = q end
                    }
                """)
                h.call("HandleQuestAutomation", "GOSSIP_SHOW")
                self.assertEqual(h.state.selected, 349)
                h.state.bags[2799] = 0
                h.fire("QUEST_TURNED_IN", 349)
                self.assertEqual(self.active(h).item, 2797)
                self.assertEqual(h.call("GetCurrent")[2].cursor, cursor)
                h.new_namespace()
                h.initialize()
                self.assertEqual(self.active(h).item, 2797)
                h.quest(348, onQuest=True, complete=False,
                        objectives=[{"text": "Corazón de Mokk: 0/1", "finished": False}])
                h.state.bags[2797] = 1
                h.globals.BagsChanged()
                self.assertGreater(h.call("GetCurrent")[2].cursor, cursor)
                self.assertTrue(h.call("GetCurrent")[2].skipped["other"])

    def test_ready_parent_or_looted_heart_bypasses_exchange_without_payment(self):
        for stage in ("heart", "ready", "delivered"):
            h = self.host(cursor=27, onQuest=stage != "delivered", complete=stage == "ready",
                          delivered=stage == "delivered")
            if stage == "heart":
                h.state.bags[2797] = 1
            h.call("Sync")
            self.assertGreater(h.call("GetCurrent")[2].cursor, 27)
            self.assertFalse(h.call("WantsQuest", "turnin", 349))

    def test_looted_heart_leads_to_fin_after_the_other_planned_deliveries(self):
        h = self.host(cursor=27)
        h.quest(607, delivered=True)
        h.quest(609, onQuest=True)
        h.state.bags[2797] = 1
        h.globals.BagsChanged()
        goal = self.active(h)
        self.assertEqual((goal.t, goal.quest, goal.npc), ("turnin", 348, 2486))
        self.assertEqual(self.arrow(h).goal.npc, 2486)

    def test_absent_parent_does_not_start_exchange_and_reacceptance_clears_payment(self):
        h = self.host(cursor=27, fangs=10)
        h.fire("QUEST_TURNED_IN", 349)
        self.assertEqual(self.active(h).item, 2797)
        h.quest(348)
        h.fire("QUEST_REMOVED", 348)
        self.assertIsNone(h.ns.char.directTurnins[349])
        self.assertFalse(h.call("WantsQuest", "turnin", 349))
        h.state.bags[2799] = 9
        h.quest(348, onQuest=True)
        h.fire("QUEST_ACCEPTED", 2, 348)
        self.assertEqual(self.active(h).item, 2799)

    def test_actual_exchange_log_entry_credits_objective_despite_delayed_bags(self):
        h = self.host(cursor=26, fangs=9)
        h.quest(349, onQuest=True, complete=True)
        h.call("Sync")
        self.assertEqual(self.active(h).npc, 1449)

    def test_failed_encounter_can_be_retried_after_its_window(self):
        h = self.host(cursor=27, fangs=10)
        h.state.bags[2799] = 0
        h.fire("QUEST_TURNED_IN", 349)
        h.quest(349, delivered=True)
        h.state.now += 180  # The last wave can still be fighting.
        h.new_namespace()
        h.initialize()
        self.assertEqual(self.active(h).item, 2797)
        h.state.now += 86400
        h.new_namespace()
        h.initialize()
        self.assertEqual(self.active(h).item, 2799)
        h.state.bags[2799] = 10
        h.call("Sync")
        self.assertEqual(self.active(h).npc, 1449)
