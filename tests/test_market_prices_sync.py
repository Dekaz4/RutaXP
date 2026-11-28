"""Exercise the external hourly updater against isolated Forever clients, without network."""
from pathlib import Path
import os
import tempfile
import unittest
from unittest.mock import patch

from lupa.lua51 import LuaRuntime

from tools import market_prices as market


NOW = 1795873200


class Feed:
    def __init__(self):
        self.requests = []
        self.ts = NOW - 2400
        self.errors = {}
        self.rows = [
            [2589, "", 28, 930], [727, "12718", 1300, 2], [727, "12722", 8900, 1],
            [727, "12718,12722", 1840, 1], [900, "2:3", 6, 1],
            [2589, "12718", 9, 0], [25, "", 278, 1],
        ]

    def __call__(self, endpoint, params):
        self.requests.append((endpoint, dict(params)))
        if endpoint in self.errors:
            raise self.errors[endpoint]
        if endpoint == "houses":
            return {"region": params["region"], "sets": [
                {"set": "B", "ruleset": "normal", "empty": False, "updated": self.ts,
                 "houses": {"alliance": 111, "horde": 114}},
            ]}
        faction = params["faction"]
        if faction in self.errors:
            raise self.errors[faction]
        return {**params, "house": 111 if faction == "alliance" else 114, "ts": self.ts,
                "fields": ["id", "bkey", "mkt", "qty"], "rows": self.rows}


class MarketPricesSyncTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.client = Path(directory.name) / "_forever_"
        self.addons = self.client / "Interface/AddOns"
        self.folder = self.addons / market.ADDON
        self.feed = Feed()

    def sync(self, now=NOW, **kwargs):
        return market.sync_market_prices(self.addons, kwargs.pop("regions", ("eu",)),
                                         kwargs.pop("rulesets", ("normal",)),
                                         kwargs.pop("factions", ("alliance",)),
                                         fetch=kwargs.pop("fetch", self.feed), now=now, **kwargs)

    def local_book(self):
        lua = LuaRuntime()
        lua.execute("ns = {}")
        for name in (self.folder / (market.ADDON + ".toc")).read_text(encoding="utf-8").splitlines():
            if name.endswith(".lua"):
                lua.execute((self.folder / name).read_text(encoding="utf-8"), market.ADDON, lua.globals().ns)
        return lua.globals().RutaXPMarketData["eu:normal:alliance"]

    def test_toc_and_lua51_keep_exact_price_only_for_requested_variant(self):
        result = self.sync()
        self.assertEqual((result.updated, result.cached, result.errors), (1, 0, {}))
        book = self.local_book()
        self.assertEqual(book.ts, self.feed.ts)
        self.assertEqual(book.prices[2589], 28)
        self.assertIsNone(book.prices[727])
        self.assertIsNone(book.prices[900])
        self.assertEqual(book.variants[727]["12722"], 8900)
        self.assertEqual(book.variants[727]["12718"], 1300)
        self.assertEqual(book.variants[727]["12718,12722"], 1840)
        self.assertIsNone(book.variants[727]["12722,12718"])
        self.assertIsNone(book.variants[727]["12719"])
        self.assertIsNone(book.variants[2589])
        self.assertEqual(book.prices[25], 278)

    def test_cached_house_skips_network_and_checks_timestamp_before_downloading_again(self):
        self.sync()
        self.feed.requests.clear()
        self.assertEqual(self.sync(NOW + market.HOUR - 1).cached, 1)
        self.assertEqual(self.feed.requests, [])
        self.assertEqual(self.sync(NOW + market.HOUR).cached, 1)
        self.assertEqual(self.feed.requests, [("houses", {"region": "eu"})])
        self.assertEqual(self.local_book().ts, self.feed.ts)

    def test_partial_failure_keeps_old_market_and_continues_other_house(self):
        self.sync(factions=("horde", "alliance"))
        original = (self.folder / "eu-normal-alliance.lua").read_bytes()
        self.feed.ts += market.HOUR
        self.feed.errors = {"alliance": OSError("sin conexión")}
        result = self.sync(NOW + market.HOUR, factions=("alliance", "horde"))
        self.assertEqual(result.errors, {"eu:normal:alliance": "sin conexión"})
        self.assertEqual(result.updated, 1)
        self.assertEqual((self.folder / "eu-normal-alliance.lua").read_bytes(), original)
        self.feed.requests.clear()
        self.assertEqual(self.sync(NOW + market.HOUR + market.RETRY - 1).errors, result.errors)
        self.assertEqual(self.feed.requests, [])
        self.feed.errors = {}
        self.assertEqual(self.sync(NOW + market.HOUR + market.RETRY).updated, 1)
        self.assertEqual(self.local_book().ts, self.feed.ts)

    def test_wrong_scope_older_or_malformed_data_never_replace_cache(self):
        self.sync()
        path = self.folder / "eu-normal-alliance.lua"
        original = path.read_bytes()
        old_ts = self.feed.ts
        self.feed.ts += market.HOUR
        for n, replacement in enumerate(({"region": "us"}, {"faction": "horde"}, {"house": 114},
                                         {"ts": old_ts - 1}, {"ts": NOW + 30 * market.HOUR},
                                         {"rows": []}, {"fields": ["a"]}, {"rows": [[1]]})):
            def malformed(endpoint, params):
                data = self.feed(endpoint, params)
                if endpoint == "items":
                    data.update(replacement)
                return data
            with self.subTest(replacement=replacement):
                result = self.sync(NOW + (n + 1) * market.HOUR, fetch=malformed)
                self.assertIn("eu:normal:alliance", result.errors)
                self.assertEqual(path.read_bytes(), original)
                self.assertEqual(self.local_book().ts, old_ts)

    def test_update_selects_region_from_client_and_respects_unavailable_ruleset(self):
        (self.client / "WTF").mkdir(parents=True)
        (self.client / "WTF/Config.wtf").write_text('SET portal "US"\n', encoding="utf-8")
        result = self.sync(regions=None, rulesets=("normal", "rp"))
        self.assertEqual(result.updated, 1)
        self.assertEqual(list(result.errors), ["us:rp:alliance"])
        self.assertTrue(all(params["region"] == "us" for _, params in self.feed.requests))

    def test_busy_update_skips_and_failed_write_preserves_file(self):
        self.sync()
        path = self.folder / "eu-normal-alliance.lua"
        original = path.read_bytes()
        with market._update_lock(self.folder) as acquired:
            self.assertTrue(acquired)
            self.assertTrue(self.sync().busy)
        self.feed.ts += market.HOUR
        original_replace = market.os.replace
        def fail_one(source, destination):
            if destination == path:
                raise PermissionError("bloqueado")
            original_replace(source, destination)
        with patch.object(market.os, "replace", side_effect=fail_one):
            self.assertIn("eu:normal:alliance", self.sync(NOW + market.HOUR).errors)
        self.assertEqual(original, path.read_bytes())

    def test_data_directory_junction_does_not_touch_its_target(self):
        outside = self.client.parent / "other-directory"
        outside.mkdir()
        self.addons.mkdir(parents=True)
        if os.name == "nt":
            import _winapi
            _winapi.CreateJunction(str(outside), str(self.folder))
        else:
            self.folder.symlink_to(outside, target_is_directory=True)
        self.addCleanup(self.folder.rmdir if os.name == "nt" else self.folder.unlink)
        with self.assertRaisesRegex(OSError, "enlace"):
            self.sync()
        self.assertEqual(list(outside.iterdir()), [])
        self.assertEqual(self.feed.requests, [])

    def test_linked_lock_cache_or_data_file_cannot_touch_an_external_file(self):
        self.folder.mkdir(parents=True)
        outside = self.client.parent / "outside.txt"
        outside.write_bytes(b"")
        for name in (".sync.lock", ".checks.json", "Bootstrap.lua", "eu-normal-alliance.lua"):
            with self.subTest(name=name):
                link = self.folder / name
                if link.exists():
                    link.unlink()
                os.link(outside, link)
                with self.assertRaisesRegex(OSError, "enlace"):
                    self.sync()
                self.assertEqual(outside.read_bytes(), b"")
                self.assertEqual(self.feed.requests, [])
                link.unlink()


if __name__ == "__main__":
    unittest.main()
