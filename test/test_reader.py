from pathlib import Path
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from pixiv_bridge import PixivGallery, PixivItem, serialize
from image_organizer.core.pixiv import _Page


class ReaderTest(unittest.TestCase):
    def test_each_page_keeps_its_own_original_preview_and_size(self):
        gallery = PixivGallery(Path("."))
        host = "https://i.pximg.net/"
        pages = [
            _Page(host + f"img-original/12345_p{i}.png", f"12345_p{i}.png",
                  w, h, host + f"preview/{i}.jpg", host + f"thumb/{i}.jpg")
            for i, (w, h) in enumerate([(800, 1200), (1600, 900), (750, 2100)])
        ]
        gallery._artwork = Mock(return_value=SimpleNamespace(pages=pages))
        item = PixivItem(path=gallery.cache, work_id="12345", title="sample")
        rows = list(map(serialize, gallery.pages(item)))
        self.assertEqual(len(rows), len(pages))
        for row, page in zip(rows, pages):
            self.assertEqual(row["original"], page.url)
            self.assertEqual(row["cover"]["url"], page.preview)
            self.assertEqual(row["thumbnail"], page.thumbnail)
            self.assertEqual((row["width"], row["height"]), (page.width, page.height))


if __name__ == "__main__":
    unittest.main()
