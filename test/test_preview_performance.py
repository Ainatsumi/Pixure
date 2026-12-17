import json
import os
from pathlib import Path
import sys
import tempfile
from threading import Event
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from image_organizer.core.image_work import ImageWork
from image_organizer.core import performance
from image_organizer.core.preview_cache import MIB, PreviewCache
from pixiv_bridge import Bridge


class PreviewCacheTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.cache = PreviewCache(self.home)
        self.addCleanup(self.cache.close)

    def create(self, category, letter, size, mtime):
        name = letter * 64 + (".png" if category == "local" else "")
        path = self.cache.path(category, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("wb") as handle:
            handle.truncate(size)
        os.utime(path, (mtime, mtime))
        return path

    def test_categories_and_clear_are_limited_to_plain_top_level_cache_files(self):
        preview = self.create("pixiv", "a", 40, 10)
        original = self.create("original", "b", 50, 20)
        local = self.create("local", "c", 60, 30)
        source = self.home / "image.png"
        source.write_bytes(b"source is never a cache entry")
        downloads = preview.parent / "downloads"
        downloads.mkdir()
        downloaded = downloads / ("d" * 64)
        downloaded.write_bytes(b"download is not a cache entry")
        stray = preview.parent / "ordinary.jpeg"
        stray.write_bytes(b"not a cache name")
        hard_link = preview.parent / ("e" * 64)
        os.link(source, hard_link)
        self.assertEqual(self.cache.snapshot()["bytes"], {"pixiv":40,"original":50,"local":60,"ugoira":0})
        self.assertEqual(self.cache.clear("original")["count"], 2)
        self.assertFalse(original.exists())
        self.assertTrue(preview.exists())
        self.assertTrue(local.exists())
        self.assertEqual(self.cache.clear("all")["count"], 0)
        self.assertEqual(source.read_bytes(), b"source is never a cache entry")
        self.assertEqual(downloaded.read_bytes(), b"download is not a cache entry")
        self.assertEqual(stray.read_bytes(), b"not a cache name")
        self.assertEqual(hard_link.read_bytes(), source.read_bytes())

    def test_cap_is_persisted_and_new_writes_evict_the_oldest_across_categories(self):
        old = self.create("local", "a", 24*MIB, 10)
        newer = self.create("pixiv", "b", 32*MIB, 20)
        self.assertEqual(self.cache.configure(64*MIB)["count"], 2)
        with self.cache.use("original", "c" * 64) as incoming:
            with incoming.open("wb") as handle:
                handle.truncate(16*MIB)
        self.assertFalse(old.exists())
        self.assertTrue(newer.exists())
        self.assertTrue(incoming.exists())
        self.assertEqual(self.cache.snapshot()["bytes"], {"local": 0, "original": 16*MIB, "pixiv": 32*MIB, "ugoira": 0})
        reconstructed=PreviewCache(self.home)
        self.addCleanup(reconstructed.close)
        self.assertEqual(reconstructed.limit, 64*MIB)
        for invalid in (1, True, 8193*MIB, "64"):
            with self.assertRaises(ValueError):
                self.cache.configure(invalid)

    def test_clear_skips_a_cache_file_being_written(self):
        existing = self.create("pixiv", "a", 1, 10)
        with self.cache.use("pixiv", existing.name):
            self.assertEqual(self.cache.clear("pixiv")["skipped"], 1)
            self.assertTrue(existing.exists())
        self.assertEqual(self.cache.clear("pixiv")["skipped"], 0)
        self.assertFalse(existing.exists())

    def test_runtime_read_refreshes_old_cache_priority(self):
        accessed = self.create("pixiv", "a", 28*MIB, 10)
        latest = self.create("pixiv", "b", 28*MIB, 20)
        self.cache.configure(64*MIB)
        with self.cache.use("pixiv", accessed.name):
            pass
        with self.cache.use("original", "c" * 64) as incoming:
            with incoming.open("wb") as handle:
                handle.truncate(16*MIB)
        self.assertTrue(accessed.exists())
        self.assertFalse(latest.exists())

    def test_bridge_operations_return_structured_results(self):
        with patch("pixiv_bridge.default_home", return_value=self.home):
            service = Bridge()
        self.addCleanup(service.stop)
        self.create("pixiv", "a", 42, 10)
        self.assertEqual(service.dispatch({"id":1,"op":"cacheStats"})["bytes"]["pixiv"], 42)
        self.assertEqual(service.dispatch({"id":2,"op":"cacheLimit","bytes":64*MIB})["limit"],64*MIB)
        clear=service.dispatch({"id":3,"op":"cacheClear","category":"all"})
        self.assertEqual(clear["count"],0)
        self.assertEqual(clear["skipped"],0)


class LoadingPerformanceTest(unittest.TestCase):
    def test_foreground_work_runs_despite_saturated_background_and_can_promote(self):
        work = ImageWork(background_workers=1)
        self.addCleanup(work.close)
        release = Event()
        self.addCleanup(release.set)
        active, foreground, promoted, discarded = Event(), Event(), Event(), Event()
        def held():
            active.set()
            release.wait(3)
        work.add("running", False, held)
        self.assertTrue(active.wait(1))
        work.add("old", False, discarded.set)
        work.add("same-visible-image", False, promoted.set)
        self.assertTrue(callable(work.discard("old")))
        work.promote("same-visible-image")
        self.assertTrue(promoted.wait(1))
        work.add("foreground", True, foreground.set)
        self.assertTrue(foreground.wait(1))
        self.assertFalse(discarded.is_set())

    def test_request_metrics_use_independent_phase_fields(self):
        with patch.object(performance, "monotonic", side_effect=[5.025, 5.065, 5.168, 5.175, 5.180]):
            token, active, started = performance.begin(5.0)
            performance.record("edgeMs", 5.025)
            performance.record("networkMs", 5.065)
            performance.record("networkMs", 5.168)
            result = performance.finish(token, active, started)
        self.assertEqual(result, {"queueMs":25, "edgeMs":40, "networkMs":110, "elapsedMs":155})


if __name__ == "__main__":
    unittest.main()
