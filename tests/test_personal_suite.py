from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from tools.verify_personal_suite import verify


ROOT = Path(__file__).resolve().parents[1]


class PersonalSuiteVerificationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.bundle = Path(tmp.name) / "suite.zip"
        entrypoints = ["Modules/OpenMap/Init.lua", "Modules/ForeverDungeonJournal/Core/Journal.lua",
                       "Core.lua", "Leveling.lua", "QuestEngine.lua", "GuideOriginal.lua", "Threat.lua",
                       "InventoryEquipment.lua", "InventoryCraftingMaterials.lua", "InventorySupplies.lua", "InventoryRules.lua",
                       "InventoryProviders.lua", "InventoryMarket.lua", "InventoryScan.lua", "InventorySort.lua", "InventoryUI.lua",
                       "InventoryTooltip.lua", "DoesItDie/DoesItDie.xml"]
        self.files = dict.fromkeys(entrypoints, "-- bundled source fixture")
        for directory in ("DoesItDie", "Media/DoesItDie"):
            for path in (ROOT / "RutaXP" / directory).iterdir():
                if path.is_file():
                    self.files[f"{directory}/{path.name}"] = path.read_bytes()
        self.files["Suite.lua"] = (ROOT / "RutaXP/Suite.lua").read_text(encoding="utf-8-sig")
        self.files["Threat.lua"] = (ROOT / "RutaXP/Threat.lua").read_text(encoding="utf-8-sig")
        self.files["Leveling.lua"] = (ROOT / "RutaXP/Leveling.lua").read_text(encoding="utf8")
        self.version_line = next(line for line in (ROOT / "RutaXP/RutaXP.toc").read_text(encoding="utf-8-sig").splitlines()
                                 if line.startswith("## Version:"))
        meta = [
            self.version_line,
            "## OptionalDeps: RutaXPMarketData",
            "## SavedVariables: OpenMapDB, ForeverDungeonJournalDB, RutaXPDB",
            "## SavedVariablesPerCharacter: OpenMapCharDB, ForeverDungeonJournalCharacterDB, RutaXPCharDB",
            "## X-OpenMap-Version: 0.8", "## X-ForeverDungeonJournal-Version: 2.1", "## X-RutaXP-Guide-Version: 0.7.36",
        ]
        self.files["RutaXP.toc"] = "\n".join(meta + ["Suite.lua"] + entrypoints)
        self.files["Bindings.xml"] = '<Bindings><Binding name="OPENMAP_FIND"/><Binding name="FOREVERDUNGEONJOURNAL_TOGGLE"/></Bindings>'

    def check(self):
        with ZipFile(self.bundle, "w") as z:
            for name, text in self.files.items():
                z.writestr("RutaXP/" + name, text)
        return verify(self.bundle)

    def test_uses_packaged_launcher_and_native_registrations(self):
        result = self.check()
        self.assertEqual(result["compiled_lua"], 37)
        self.assertEqual(set(result["registrations"]), {"Alliance", "Horde"})
        self.assertEqual(sum(result["registrations"].values()), 57)

    def test_rejects_unloaded_threat_module(self):
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace("\nThreat.lua", "")
        with self.assertRaisesRegex(ValueError, "Missing threat module"):
            self.check()

    def test_rejects_unloaded_damage_module_or_missing_texture(self):
        stripe = self.files.pop("Media/DoesItDie/Stripes.tga")
        with self.assertRaisesRegex(ValueError, "Missing Does It Die texture"):
            self.check()
        self.files["Media/DoesItDie/Stripes.tga"] = stripe
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace("\nDoesItDie/DoesItDie.xml", "")
        with self.assertRaisesRegex(ValueError, "Missing Does It Die module"):
            self.check()

    def test_rejects_inventory_file_present_but_not_loaded(self):
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace("\nInventoryMarket.lua", "")
        with self.assertRaisesRegex(ValueError, "Missing inventory module"):
            self.check()

    def test_rejects_restedxp_code_and_changed_or_missing_original_guides(self):
        rxp = "Modules/RXPGuides/RXPGuides.lua"
        self.files[rxp] = "-- old runtime"
        with self.assertRaisesRegex(ValueError, "Unexpected RestedXP"):
            self.check()
        del self.files[rxp]
        path = "Leveling.lua"
        self.files[path] += "\n-- changed"
        with self.assertRaisesRegex(ValueError, "differs from RutaXP"):
            self.check()
        del self.files[path]
        with self.assertRaisesRegex(ValueError, "Missing file in load graph"):
            self.check()

    def test_rejects_changes_inside_reviewed_chapter(self):
        source = self.files["Leveling.lua"]
        self.assertIn("Habla primero con el sargento Yohwa", source)
        self.files["Leveling.lua"] = source.replace("Habla primero con el sargento Yohwa", "Espera a Thorsen", 1)
        with self.assertRaisesRegex(ValueError, "alliance/30-40/04-stranglethorn-vale differs"):
            self.check()

    def test_rejects_revised_guides_in_an_older_suite(self):
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace(self.version_line, "## Version: 1.2.15")
        with self.assertRaisesRegex(ValueError, "alliance/30-40/04-stranglethorn-vale differs"):
            self.check()

    def test_rejects_arathi_handoff_in_a_pre_handoff_suite(self):
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace(self.version_line, "## Version: 1.2.23")
        with self.assertRaisesRegex(ValueError, "alliance/30-40/05-arathi-highlands differs"):
            self.check()

    def test_rejects_unbagwa_changes_in_a_pre_ritual_suite(self):
        self.files["RutaXP.toc"] = self.files["RutaXP.toc"].replace(self.version_line, "## Version: 1.2.30")
        with self.assertRaisesRegex(ValueError, "alliance/40-50/01-stranglethorn-vale differs"):
            self.check()

    def test_rejects_changes_to_arathi_giver(self):
        heading = "Phin Odelic · Costasur"
        self.assertEqual(self.files["Leveling.lua"].count(heading), 1)
        self.files["Leveling.lua"] = self.files["Leveling.lua"].replace(heading, "Quae")
        with self.assertRaisesRegex(ValueError, "alliance/30-40/05-arathi-highlands differs"):
            self.check()

    def test_rejects_changes_inside_reviewed_horde_chapter(self):
        title = "Basiliscos y aldea Sangrapellejo"
        self.assertIn(title, self.files["Leveling.lua"])
        self.files["Leveling.lua"] = self.files["Leveling.lua"].replace(title, "Otro destino", 1)
        with self.assertRaisesRegex(ValueError, "horde/30-40/02-stranglethorn-vale differs"):
            self.check()

    def test_rejects_broken_module_reference_before_shipping(self):
        self.files["Modules/OpenMap/Init.lua"] = r'local t="Interface\\AddOns\\OpenMap\\Media\\lost.tga"'
        with self.assertRaisesRegex(ValueError, "Unrelocated"):
            self.check()
