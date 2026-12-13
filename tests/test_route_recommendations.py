"""First login, adaptive suggestions and cross-chapter recovery with shipping Lua."""

import unittest

from test_addon import ADDON
from test_recovery import RecoveryHost


def host(level, zone, journal=None, saved=None, catalog=True):
    h = RecoveryHost(catalog)
    for module in ("GroupQuestData", "Adaptation", "RestedQuestState", "QuestFocus", "GuideRestore"):
        h.load((ADDON / (module + ".lua")).read_text(encoding="utf-8-sig"), "RutaXP", h.ns)
    h.load_recovery()
    h.state.level, h.state.mapID, h.state.classToken = level, zone, "ROGUE"
    if saved:
        h.globals.RutaXPCharDB = h.table(saved)
    h.state.entries = h.table([{"questID": q} for q in journal or {}])
    for q, ready in (journal or {}).items():
        h.quest(q, onQuest=True, complete=ready)
    return h


class RouteRecommendationTests(unittest.TestCase):
    def test_map_does_not_override_level_or_blocked_pickup(self):
        for level, zone in [(20, 1446), (30, 1429), (15, 1433)]:
            with self.subTest(level=level, zone=zone):
                h = host(level, zone)
                h.ready()
                guide = h.call("GetCurrent")[0]
                self.assertLessEqual(guide.minLevel, level)
                self.assertGreaterEqual(guide.maxLevel, level)
                self.assertNotEqual(h.active()[2], "blocked")
                self.assertEqual(h.call("DetectZoneGuide", True)[0].id, guide.id)

    def test_partial_journal_uses_live_action_without_marking_other_quests(self):
        for level, zone, quest, ready, step, other in [
                (6, 1429, 60, False, 24, 62), (13, 1436, 102, True, 13, 109)]:
            with self.subTest(quest=quest):
                h = host(level, zone, {quest: ready})
                h.ready()
                guide, visit, state = h.call("GetCurrent")
                self.assertEqual(state.cursor, step)
                goal, _, status, _ = h.active()
                self.assertEqual((goal.quest, status), (quest, "active"))
                self.assertEqual(goal.t, "turnin" if ready else "collect")
                self.assertFalse(h.call("IsQuestDelivered", other))
                self.assertFalse(list(state.confirmed.keys()))
                self.assertFalse(state.skipped and list(state.skipped.keys()))
                self.assertIn(other, [b.questID for b in h.blockers().values()])
                self.assertEqual(guide.steps[step].title, visit.title)

    def test_saved_manual_and_duo_cursors_are_not_replaced_by_journal(self):
        elwynn = "forever/alliance/human/01-elwynn-forest"
        for saved, cursor in [({"activeGuide": elwynn, "progress": {elwynn: {"cursor": 2, "review": True}}}, 2),
                              ({"auto": False}, 1), ({"duo": {"enabled": True}}, 1)]:
            with self.subTest(saved=saved):
                h = host(6, 1429, {60: False}, saved)
                h.ready()
                self.assertEqual(h.cursor(elwynn), cursor)
                self.assertIsNone(h.call("GetProgress", elwynn).journalEntry)

    def test_existing_objective_can_join_after_a_blocked_intro_without_finishing_it(self):
        h = host(12, 1429, {105: False}, catalog=False)
        h.guide("local", status="beta", minLevel=10, maxLevel=13, zone=1429, steps=[
            {"title": "Prerequisite", "goals": [{"t": "accept", "quest": 101, "pre": [100]}]},
            {"title": "In progress", "goals": [{"t": "kill", "quest": 105, "map": 1429}]},
        ])
        h.guide("away", status="beta", minLevel=10, maxLevel=13, zone=1436, steps=[
            {"title": "Other", "goals": [{"t": "accept", "quest": 106}]},
        ])
        h.ready()
        self.assertEqual((h.ns.char.activeGuide, h.cursor("local"), h.active()[0].quest), ("local", 2, 105))
        self.assertFalse(h.call("IsQuestDelivered", 101))
        h.quest(105, onQuest=True, complete=True)
        h.call("Sync")
        self.assertIsNone(h.call("GetProgress", "local").journalEntry)

    def test_both_pickers_share_session_preference_and_recheck_eligibility(self):
        h = host(12, 1429, catalog=False)
        for quest, name in enumerate(("first", "preferred", "blocked", "group", "high"), 100):
            goal = {"t": "accept", "quest": quest}
            if name == "blocked":
                goal["pre"] = [900]
            if name == "group":
                goal["group"] = True
            h.guide(name, status="beta", minLevel=20 if name == "high" else 10, maxLevel=20,
                    zone=1429, steps=[{"title": name, "goals": [goal]}])
        h.ns.Session = h.lua.eval('{GuidePreference=function(_,id) return id=="first" and 0 or id=="preferred" and 9 or 18 end}')
        h.ready()
        self.assertEqual(h.ns.char.activeGuide, "preferred")
        h.call("SelectGuide", "first")
        a = h.ns.Adaptation
        suggestions = a.GetSuggestions(a)
        choice = next(i for i, row in suggestions.items() if row.guideID)
        self.assertEqual(suggestions[choice].guideID, h.call("GetRecommendedGuide").id)
        self.assertEqual(suggestions[choice].guideID, "preferred")
        h.quest(101, delivered=True)
        self.assertFalse(a.ApplySuggestion(a, choice)[0])
        self.assertEqual(h.ns.char.activeGuide, "first")
        h.ns.Duo = h.lua.eval('{GetContext=function() return {enabled=true,known=true,online=true,sameParty=true,partnerLevel=8} end}')
        self.assertIsNone(h.call("GetRecommendedGuide"))

    def test_optional_book_does_not_block_solo_and_is_recoverable_across_chapters(self):
        h = host(38, 1417)
        h.ready()
        guide_id = "forever/alliance/30-40/05-arathi-highlands"
        h.ns.char.activeGuide = guide_id
        guide = h.ns.guides[guide_id]
        state = h.call("GetProgress", guide_id)

        def status(si, gi):
            state.cursor = si
            visit = guide.steps[si]
            self.assertEqual(visit.goals[gi].quest, 538)
            return h.call("GetGoalStatus", visit.goals[gi], visit, state, gi, guide)[0]

        self.assertEqual(status(12, 4), "skip")
        self.assertEqual(status(16, 3), "skip")
        h.quest(538, onQuest=True, complete=True)
        self.assertEqual(status(16, 3), "active")
        h.quest(538)
        h.ns.char.optional = True
        self.assertEqual(status(12, 4), "blocked")
        self.assertIn("libro", h.blockers()[1].reason)
        h.lua.execute("function GetItemCount(id) return id==2794 and 1 or 0 end")
        steps = h.blockers()[1].plan.steps
        self.assertEqual([(s.sourceGuideID.split("/")[-1], s.goals[1].t) for s in steps.values()],
                         [("05-duskwood", "accept"), ("06-ashenvale", "turnin")])
        self.assertTrue(h.start()[0])
        h.quest(337, onQuest=True, complete=True)
        h.call("Sync")
        self.assertEqual(h.active()[0].t, "turnin")
        h.fire("QUEST_TURNED_IN", 337)
        h.ns.char.optional = False
        self.assertEqual(h.ns.char.activeGuide, guide_id)
        self.assertEqual(status(12, 4), "active")
