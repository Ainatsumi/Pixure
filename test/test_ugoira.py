from io import BytesIO
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile
from threading import Event

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from pixiv_bridge import PixivGallery, serialize
from image_organizer.core import ugoira


class UgoiraTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.gallery = PixivGallery(Path(temp.name))
        self.cache = self.gallery.preview_cache
        self.addCleanup(self.cache.close)
        self.meta = dict(src="https://i.pximg.net/img-zip-ugoira/img/12345_ugoira600x600.zip",
                         frames=[dict(file="000001.png", delay=100), dict(file="000000.png", delay=375)])
        self.output = BytesIO()
        with ZipFile(self.output, "w") as bundle:
            for i, color in enumerate(("red", "blue")):
                data = BytesIO()
                Image.new("RGB", (8, 4), color).save(data, "PNG")
                bundle.writestr(f"{i:06d}.png", data.getvalue())

    def fetch(self, url, stream, cancel):
        stream.write(self.output.getvalue())

    def test_order_cache_repair_and_clear(self):
        with patch.object(ugoira, "_fetch", side_effect=self.fetch) as fetch:
            result = ugoira.prepare(self.cache, "12345", self.meta)
            path = Path(result["path"])
            first = path.read_bytes()
            n = int.from_bytes(first[:4], "big")
            with Image.open(BytesIO(first[4:n+4])) as img:
                self.assertEqual(img.getpixel((0, 0)), (0, 0, 255))
            self.assertEqual(result["delays"], [100, 375])
            self.assertEqual(ugoira.prepare(self.cache, "12345", self.meta), result)
            self.assertEqual(fetch.call_count, 1)
            path.write_bytes(first[:-1])
            ugoira.prepare(self.cache, "12345", self.meta)
            self.assertEqual(fetch.call_count, 2)
            self.assertEqual(self.cache.snapshot()["bytes"]["ugoira"], len(first))
            self.cache.clear("ugoira")
            self.assertFalse(path.exists())

    def test_invalid_frames_abort_without_publication(self):
        with patch.object(ugoira, "_fetch", side_effect=self.fetch):
            for filename, delay in [("../escape.png", 20), ("000001.png", 0), ("999999.png", 25)]:
                self.meta["frames"][0] = dict(file=filename, delay=delay)
                with self.assertRaises((OSError, ValueError)):
                    ugoira.prepare(self.cache, "12345", self.meta)
            self.assertEqual(self.cache.snapshot()["count"], 0)
            self.assertEqual(list(self.cache.path("ugoira", "").iterdir()), [])

    def test_cancellation(self):
        stop = Event()
        stop.set()
        with self.assertRaises(InterruptedError):
            ugoira.prepare(self.cache, "12345", self.meta, stop)

    def test_list_kinds(self):
        items = self.gallery._list_items([dict(id="12345", url="https://i.pximg.net/test.jpg", **kind)
                                          for kind in (dict(illustType=2), dict(illust_type="2"), dict())])
        self.assertEqual([serialize(i)["animated"] for i in items], [True, True, False])
