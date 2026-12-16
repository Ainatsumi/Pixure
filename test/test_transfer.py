import hashlib
import io
import json
import os
from email.message import Message
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

from PIL import Image

sys.path.insert(0, os.getenv("PIXURE_TEST_BRIDGE") or str(Path(__file__).resolve().parents[1] / "bridge"))
from pixiv_bridge import PixivGallery, PixivItem
from image_organizer.core import pixiv


class TransferTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        data = io.BytesIO()
        Image.effect_noise((800, 600), 50).convert("RGB").save(data, "JPEG")
        self.raw = data.getvalue()
        self.page = pixiv._Page("https://i.pximg.net/img-original/12345_p1.jpg", "12345_p1.jpg", 800, 600)
        self.path = self.root / "12345" / self.page.filename
        self.progress = []

    def download(self, raw, length=None, copy=False):
        stream = io.BytesIO(raw)
        stream.status = 200
        stream.headers = Message()
        stream.headers["Content-Type"] = "image/jpeg"
        if length is not None:
            stream.headers["Content-Length"] = str(length)
        with patch.object(pixiv, "build_opener") as opener:
            opener.return_value.open.return_value = stream
            pixiv.download_work("12345", self.root, self.root, pages=[self.page, self.page],
                                page_index=1, save_copy=copy,
                                on_progress=lambda n, *_: self.progress.append(n))

    def test_truncation_then_retry(self):
        for length in (None, len(self.raw)):
            with self.assertRaises(OSError):
                self.download(self.raw[:len(self.raw)//2], length)
            self.assertFalse(self.path.exists())
            self.assertEqual(max(self.progress), 0)
        with self.assertRaises(OSError):
            self.download(self.raw, len(self.raw)+1)
        self.download(self.raw, len(self.raw))
        self.assertEqual(self.path.read_bytes(), self.raw)
        self.assertEqual(self.progress[-1], 1)
        record = json.loads(pixiv._record_path(self.path).read_text())
        self.assertEqual(record, dict(work="12345", page=2, source=self.page.url,
                                     size=len(self.raw), sha256=hashlib.sha256(self.raw).hexdigest()))

    def test_conflicts_are_non_destructive(self):
        self.download(self.raw)
        Image.new("RGB", (800, 600)).save(self.path)
        original = self.path.read_bytes()
        for _ in range(2):
            with self.assertRaises(FileExistsError):
                self.download(self.raw)
            pixiv._record_path(self.path).unlink(missing_ok=True)
        self.download(self.raw, copy=True)
        self.assertEqual(self.path.read_bytes(), original)
        self.assertEqual(self.path.with_name("12345_p1 (1).jpg").read_bytes(), self.raw)
        self.path.write_bytes(self.raw)
        self.download(self.raw)
        self.download(b"")  # verified receipt avoids a second transfer

    def test_refresh_only_requested_cache(self):
        gallery = PixivGallery(self.root)
        gallery.cache.mkdir(parents=True)
        url = self.page.url
        item = PixivItem(path=gallery._cache_path(url), image_url=url)
        item.path.parent.mkdir(parents=True, exist_ok=True)
        item.path.write_bytes(b"bad")
        other = gallery._cache_path("other")
        other.write_bytes(b"keep")
        gallery._read_image = Mock(return_value=self.raw)
        self.assertEqual(gallery.image_path(item, refresh=True).read_bytes(), self.raw)
        self.assertEqual(other.read_bytes(), b"keep")
        gallery._read_image.assert_called_once()
        with self.assertRaises(ValueError):
            gallery.image_path(PixivItem(path=other, image_url=url), refresh=True)
        gallery._read_image.return_value = self.raw[:len(self.raw)//2]
        with self.assertRaises(OSError):
            gallery.image_path(item, refresh=True)
        self.assertFalse(item.path.exists())
