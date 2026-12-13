"""Verify the Journey rows against the actual 0.7.36 guide objectives."""
import unittest

from test_access_navigation import ADDON, AccessHost
from test_duo_journey import primitive_copy


CASES = (
    ("alliance/dwarf-gnome/01-dun-morogh", 34, 1, 98326,
     ("Frosthowl", "Sack of Fish", "botín"), ("Gretta Ganter",)),
    ("alliance/skyborne/01-zephras-isle", 44, 3, 94568,
     ("Talaanis Shadowsong", "diálogo"), ("conversación",)),
    ("alliance/30-40/02-desolace", 12, 5, 1440,
     ("Escolta a Dalinda", "fortaleza", "diario"), ("Si no la ves", "donde aceptaste", "Punta de Nijel")),
    ("alliance/30-40/03-ashenvale", 25, 3, 1046,
     ("Vara de transformación de Dartol", "calavera", "Ran Sangradientes"), ("Raene Correlobo",)),
    ("horde/undead/01-tirisfal-glades", 22, 2, 99134,
     ("Rémol", "Executor's Motivator", "5 guardias inactivos"), ("Ejecutor Zygand",)),
    ("horde/skyborne/01-zephras-isle", 63, 4, 92640,
     ("Valennia", "Ayessa", "Elaadrin", "oeste"), ("Dawnsinger", "Evengale", "Stormfist")),
)


def original_guide(guide, step, index):
    h = AccessHost("forever/" + guide, step, index)
    h.h.lua.execute("getmetatable(UIParent).__index.GetTexture = function(frame) return frame.texture end")
    h.h.lua.execute((ADDON / "GuideOriginal.lua").read_bytes(), "RutaXP", h.ns)
    h.s.level = 40
    h.s.faction = "Horde" if guide.startswith("horde") else "Alliance"
    if "skyborne" in guide:
        h.s.raceToken = "Skyborne"
    elif "undead" in guide:
        h.s.raceToken = "Scourge"
    for i in range(1, index):
        prior = h.step.goals[i]
        if prior.t == "turnin" and prior.quest != h.goal.quest:
            h.s.quests[prior.quest] = h.h.table({"delivered": True})
    for quest in (h.goal.pre or {}).values():
        h.s.quests[quest] = h.h.table({"delivered": True})
    h.ns.RefreshUI(h.ns)
    return h


class JourneyInstructionTests(unittest.TestCase):
    def test_six_mechanics_preserve_native_progress_and_click_targets(self):
        for guide, step, index, quest, hint, details in CASES:
            with self.subTest(guide=guide, quest=quest):
                h = original_guide(guide, step, index)
                before, goal = h.progress(), primitive_copy(h.goal)
                panel = h.ns.OriginalGuidePresentation
                row = next(r for r in panel.Tasks().values() if r.isCurrent)
                self.assertEqual((row.questID, row.action, row.goalIndex), (quest, "complete", index))
                self.assertIn("Progreso observado", row.text)
                for phrase in hint:
                    self.assertIn(phrase, row.text)
                for phrase in details:
                    self.assertIn(phrase, row.details)
                self.assertNotIn("referencia del objetivo", row.details)
                self.assertLessEqual(len(row.text.splitlines()[-1].encode("utf-8")), 160)
                self.assertEqual(row.goalTitle, row.frame.goalTitle)
                h.h.lua.execute("""
                    local row = ...
                    function row.frame:GetScript(name) return self.scripts[name] end
                    row.frame:SetScript("OnClick", function(frame, button)
                        TEST.clickedIndex, TEST.clickedButton = frame.goalIndex, button
                    end)
                """, row)
                panel.ClickTask(row, "LeftButton")
                self.assertEqual((h.s.clickedIndex, h.s.clickedButton), (index, "LeftButton"))
                self.assertEqual(h.progress(), before)
                self.assertEqual(primitive_copy(h.goal), goal)

    def test_escort_pickup_explains_the_exit_and_absent_npc_before_leaving(self):
        h = original_guide("alliance/30-40/02-desolace", 12, 2)
        rows = list(h.ns.OriginalGuidePresentation.Tasks().values())
        pickup = next(row for row in rows if row.isCurrent)
        self.assertEqual((pickup.action, pickup.questID), ("accept", 1440))
        self.assertIn("Si no la ves", pickup.details)
        note = next(row for row in rows if row.action == "note" and not row.preview)
        self.assertIn("Dalinda se aleja", note.text)
        self.assertNotIn("Lead Dalinda", note.text)


if __name__ == "__main__":
    unittest.main()
