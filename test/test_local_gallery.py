from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from threading import Event
import unittest
from unittest.mock import patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
import pixiv_bridge
from image_organizer.core import pixiv
from image_organizer.core.local_images import local_info, local_preview, scan_local_batches


class LocalImagesTest(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.cache = self.root / "previews"

    def test_orientation_and_full_pixels_leave_source_unchanged(self):
        path = self.root / "rotated.jpg"
        exif = Image.Exif()
        exif[274] = 6
        Image.new("RGB", (2600, 1100), "green").save(path, exif=exif)
        original = path.read_bytes()
        item = local_info(path)
        self.assertEqual((item["width"], item["height"]), (1100, 2600))
        for edge in (480, 2400, None):
            with Image.open(local_preview(path, edge, self.cache)) as image:
                self.assertEqual(image.height, edge or 2600)
                self.assertAlmostEqual(image.width / image.height, 1100 / 2600, places=2)
                self.assertIsNone(image.getexif().get(274))
        self.assertEqual(path.read_bytes(), original)

    def test_static_gif_and_corrupt_image_error(self):
        gif = self.root / "two.gif"
        Image.new("RGB", (80, 70), "red").save(
            gif, save_all=True, append_images=[Image.new("RGB", (80, 70), "blue")],
        )
        self.assertTrue(local_info(gif)["staticPreview"])
        with Image.open(local_preview(gif, None, self.cache)) as frame:
            self.assertEqual(frame.n_frames, 1)
            self.assertEqual(frame.convert("RGB").getpixel((0, 0)), (255, 0, 0))
        corrupt = self.root / "broken.jpg"
        corrupt.write_bytes(b"not an image")
        self.assertIn("损坏", local_info(corrupt)["previewError"])
        with self.assertRaisesRegex(OSError, "无法预览本地图片"):
            local_preview(corrupt, 480, self.cache)
        self.assertEqual(corrupt.read_bytes(), b"not an image")

    def test_batches_and_invalid_root(self):
        for i in range(35):
            Image.new("RGB", (5, 5)).save(self.root / f"item{i}.png")
        batches = []
        self.assertEqual(scan_local_batches(self.root, Event(), batches.append), 35)
        self.assertEqual([len(batch) for batch in batches], [32, 3])
        with self.assertRaisesRegex(ValueError, "找不到"):
            scan_local_batches(self.root / "missing", Event(), batches.append)

    def test_cancel_stops_only_the_corresponding_scan(self):
        messages = []
        with patch.object(pixiv_bridge, "default_home", return_value=self.root / "state"):
            bridge = pixiv_bridge.Bridge()
        for i in range(33):
            Image.new("RGB", (5, 5)).save(self.root / f"item{i}.png")

        def report(message):
            messages.append(message)
            if message["id"] == 201 and "batch" in message:
                bridge.cancel(201)

        bridge.send = report
        old = bridge.register(201)
        next_scan = bridge.register(202)
        bridge.execute({"id": 201, "op": "localScan", "directory": str(self.root)}, old)
        self.assertTrue(old.is_set())
        self.assertFalse(next_scan.is_set())
        self.assertEqual([m.get("code") for m in messages], [None, "cancelled"])
        bridge.execute({"id": 202, "op": "localScan", "directory": str(self.root)}, next_scan)
        self.assertEqual(messages[-1], {"id": 202, "result": 33})
        self.assertFalse(bridge.active)

    def test_cancelled_download_keeps_saved_page_but_not_partial(self):
        with patch.object(pixiv_bridge, "default_home", return_value=self.root / "state"):
            bridge = pixiv_bridge.Bridge()
        messages = []
        bridge.send = messages.append
        dest = self.root / "saved"
        source = self.root / "image.jpg"
        Image.new("RGB", (45, 55), "green").save(source)
        raw = source.read_bytes()
        pages = [pixiv._Page(f"https://i.pximg.net/img-original/12345_p{i}.jpg",
                             f"12345_p{i}.jpg", 45, 55) for i in range(2)]
        calls = []
        stop_on_second = True

        def transfer(page, staged, cancel):
            calls.append(page.filename)
            if page == pages[1] and stop_on_second:
                staged.write_bytes(raw[:len(raw)//2])
                bridge.cancel(301)
                pixiv._check_cancel(cancel)
            staged.write_bytes(raw)

        def gallery_download(work, directory, progress, cancel, **options):
            return pixiv.download_work(work, directory, self.root, progress, cancel,
                                       pages=pages, **options)

        bridge.gallery.download = gallery_download
        request = {"id": 301, "op": "download", "work": "12345", "directory": str(dest)}
        with patch.object(pixiv, "_download", side_effect=transfer):
            bridge.execute(request, bridge.register(301))
            files = dest / "12345"
            self.assertEqual(messages[-1]["code"], "cancelled")
            self.assertEqual((files / pages[0].filename).read_bytes(), raw)
            self.assertFalse((files / pages[1].filename).exists())
            self.assertEqual(len(list(files.glob("*"))), 2)
            stop_on_second = False
            request = {**request, "id": 302}
            bridge.execute(request, bridge.register(302))
        self.assertEqual(calls, [pages[0].filename, pages[1].filename, pages[1].filename])
        self.assertEqual(messages[-1]["result"], str(files))
        self.assertEqual((files / pages[1].filename).read_bytes(), raw)


if __name__ == "__main__":
    unittest.main()
