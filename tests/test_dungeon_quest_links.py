import hashlib
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile

from lupa.lua51 import LuaRuntime

from tools import build_dungeon_quest_links as generator


class DungeonQuestLinksTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        lua = LuaRuntime()
        ns = lua.table()
        lua.execute(
            (generator.ROOT / "RutaXP/DungeonQuestData.lua").read_text(
                encoding="utf-8"
            ),
            "RutaXP",
            ns,
        )
        cls.data = ns.DungeonQuestData

    def test_real_inside_outside_and_shared_followups(self):
        qs = self.data.quests
        self.assertEqual(self.data.dungeons["The Deadmines"].instanceID, 36)
        self.assertIn(167, list(self.data.dungeons["The Deadmines"].quests.values()))
        self.assertEqual(
            (qs[167].pickup.npc, qs[167].pickup.map, qs[167].pickup.inside),
            (656, 1453, False),
        )
        self.assertEqual((qs[96395].pickup.inside, qs[96395].pickup.map), (True, None))
        self.assertEqual((qs[2948].pickup.inside, qs[2948].pickup.map), (False, 1455))
        self.assertIn(155, list(qs[214].pre.values()))
        self.assertTrue(qs[214].workInside)
        self.assertEqual(qs[79946].classToken, "PALADIN")
        self.assertTrue(qs[7761].unavailable)
        self.assertIsNone(qs[2930001])  # Punch-card checklist; not a quest ID.

    def test_zulfarrak_introductory_trips_are_optional_and_main_quests_stand_alone(self):
        quests = self.data.quests
        for intro, target, contact in ((2769, 2770, 4453), (2861, 2846, 6546), (2864, 2865, 7876)):
            self.assertEqual(quests[intro].breadcrumbFor, target)
            self.assertEqual(quests[target].pickup.npc, contact)
            self.assertIsNone(quests[target].pre)
            self.assertIsNone(quests[target].preAll)
            self.assertTrue(quests[target].workInside)
        # A note also links to the required paladin chain in Scarlet Monastery.
        self.assertIsNone(quests[79963].breadcrumbFor)
        self.assertIsNone(quests[79970].breadcrumbFor)

    def test_maraudon_pylon_chain_unlocks_one_pickup_at_a_time(self):
        quests = self.data.quests
        chain = (92914, 96010, 96018, 93016, 93394, 93341, 93594, 93404, 93601, 93604)
        pylon = quests[chain[0]]
        self.assertEqual((pylon.pickup.map, pylon.pickup.x, pylon.pickup.y), (2652, 43.6, 34.2))
        self.assertIsNone(pylon.pre)
        self.assertIsNone(pylon.preAll)
        for previous, following in zip(chain, chain[1:]):
            self.assertEqual(generator.ARRAY(quests[following].preAll), [previous], following)
        self.assertEqual(generator.ARRAY(self.data.dungeons["Maraudon"].preparationChain), list(chain[:8]))
        self.assertTrue(quests[93404].workInside)

    def test_maraudon_prerequisite_objectives_match_game_order_and_map(self):
        quests = self.data.quests
        expected = {
            # Inspect the three pylons in Shen'dralas.
            92914: [(2652, 43.5, 34.2, None), (2652, 73.0, 23.3, None), (2652, 47.0, 78.0, None)],
            # Two separate quest items in Desolace, first Magram then Gelkis.
            96010: [(1443, 68.1, 79.1, 255656), (1443, 36.1, 85.6, 255657)],
            # Take the sieve, then repair the western and eastern pylons.
            96018: [(2652, 46.0, 78.1, 255662), (2652, 43.5, 34.2, None), (2652, 73.0, 23.3, None)],
            93341: [(2652, 71.6, 79.6, None)],
            93404: [(1443, 29.1, 62.5, 258296), (2652, 69.9, 72.1, None)],
        }
        for quest_id, locations in expected.items():
            points = generator.ARRAY(quests[quest_id].workObjectives)
            self.assertEqual([(p.map, p.x, p.y, p.item) for p in points], locations)
            for index, point in enumerate(points, start=1):
                self.assertEqual(point["index"], index)
                self.assertEqual(point.f, "l")
                self.assertTrue(point.name)
                expected_gate = 1 if quest_id in (96018, 93404) and index > 1 else None
                self.assertEqual(point.requiresObjective, expected_gate)
                if point.item:
                    self.assertEqual(point["count"], 1)
        vial, tree = generator.ARRAY(quests[93404].workObjectives)
        self.assertTrue(vial.inside)
        self.assertIs(tree.inside, False)
        self.assertIsNone(tree.npc)
        orbs = quests[96018].workReagent
        self.assertEqual((orbs.map, orbs.x, orbs.y, orbs.item), (2652, 46.0, 37.4, 255667))
        self.assertEqual((orbs.countPerObjective, generator.ARRAY(orbs.indices)), (4, [2, 3]))
        self.assertEqual((quests[96010].turnin.map, quests[96010].turnin.npc), (2652, 253471))
        for quest_id in (93016, 93394, 93594):
            self.assertEqual(dict(quests[quest_id].work), dict(quests[quest_id].turnin))

    def test_optional_referrals_never_hide_a_declared_prerequisite(self):
        quests = self.data.quests
        for quest in quests.values():
            if quest.breadcrumbFor:
                self.assertIsNotNone(quests[quest.breadcrumbFor])
            for kind in ("pre", "preAll"):
                for parent in generator.ARRAY(quest[kind]):
                    self.assertIsNone(quests[abs(parent)].breadcrumbFor)

    def test_every_reachable_quest_is_named_and_prerequisites_form_a_dag(self):
        finished, pending = set(), set()

        def visit(id):
            if id in finished:
                return
            self.assertNotIn(id, pending)
            pending.add(id)
            q = self.data.quests[id]
            self.assertTrue(q.title, id)
            for kind in ("pre", "preAll"):
                for previous in generator.ARRAY(q[kind]):
                    visit(abs(previous))
            pending.remove(id)
            finished.add(id)

        for dungeon in self.data.dungeons.values():
            self.assertLessEqual(dungeon.minLevel, dungeon.maxLevel)
            for q in dungeon.quests.values():
                visit(q)
            for q in generator.ARRAY(dungeon.followups):
                visit(q)
        self.assertEqual(finished, set(self.data.quests.keys()))
        for q in self.data.quests.values():
            for point in (q.pickup, q.turnin):
                if point.map:
                    self.assertTrue(0 <= point.x <= 100 and 0 <= point.y <= 100)
                    self.assertIn(point.f, ("e", "l"))
                    self.assertIsNot(point.inside, True)

    def test_selects_only_first_party_active_forever_dsl_and_converts_world_coordinates(
        self,
    ):
        with TemporaryDirectory() as tmp:
            archive = Path(tmp) / "official.zip"
            with ZipFile(archive, "w") as z:
                z.writestr(
                    "RX/Guides/forever/Alliance-example.lua",
                    "#name Westfall\nstep\n.accept 42\n--.turnin 404\nstep\n"
                    ".goto 1436/0,50,0\n.turnin 42\n.complete 43,2\nstep\n"
                    "#completewith next\n.goto 1436/0,80,0\n.complete 44,1\nstep\n"
                    ".goto 1436/0,50,0\n.goto 1436/0,80,0\n.turnin 45\nstep\n"
                    ".goto 1436/0,50,0\n.turnin 46\nstep\n.goto 1436/0,70,0\n.turnin 46",
                )
                z.writestr(
                    "RX/Guides/forever/dungeon/guide.lua",
                    "#name 18-20 The Deadmines\nstep\n"
                    ".goto 1436/0,50,0\n.accept 51\n.complete 51,1\nstep\n.turnin 52",
                )
                z.writestr(
                    "RX/lang/Guides-esES/forever/dungeon/guide.lua", ".accept 7654"
                )
                z.writestr("RX/Guides/other/imported.lua", ".accept 12345")
            with self.assertRaises(ValueError):
                generator.rxp_facts(archive, {})
            frames = {
                "1436": {"c": 0, "left": 100, "right": 0, "top": 10, "bottom": -30}
            }
            with patch.object(
                generator,
                "ARCHIVE_HASH",
                hashlib.sha256(archive.read_bytes()).hexdigest(),
            ):
                world, dungeon, acts, places, targets = generator.rxp_facts(
                    archive, frames
                )
            self.assertEqual(world, {42, 43, 44, 45, 46})
            self.assertEqual(dungeon, {51, 52})
            self.assertEqual(acts["Deadmines", "complete"], {51})
            self.assertEqual(
                places[51, "pickup"], {"map": 1436, "x": 50, "y": 25, "f": "e"}
            )
            self.assertEqual(set(targets), {42, 43})
            point = {"map": 1436, "x": 50, "y": 25, "f": "e", "faction": "Alliance"}
            self.assertEqual(targets[42], {"turnin": point})
            self.assertEqual(targets[43], {"work": {**point, "objectiveIndex": 2}})
