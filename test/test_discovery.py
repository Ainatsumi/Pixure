from pathlib import Path
import sys
import unittest
from unittest.mock import Mock
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from image_organizer.core.pixiv_gallery import PixivGallery, PixivSearchFilters
from pixiv_bridge import serialize


class DiscoveryTest(unittest.TestCase):
    def test_advanced_query(self):
        gallery = PixivGallery(Path("."))
        gallery._list_json = Mock(return_value={"body": {"illustManga": {"data": [], "total": 140}}})
        filters = PixivSearchFilters.from_wire({
            "type": "all", "oldest": True, "safe": True, "excludeAI": True,
            "minWidth": 1800, "exactTag": True, "start": "2026-10-01",
        })
        _, more = gallery._search_works(None, "猫 & 花", 2, filters)
        self.assertTrue(more)
        args = parse_qs(urlsplit(gallery._list_json.call_args.args[1]).query)
        self.assertEqual(args, {
            "word": ["猫 & 花"], "order": ["date"], "mode": ["safe"], "p": ["2"],
            "type": ["all"], "s_mode": ["s_tag_full"], "scd": ["2026-10-01"],
            "ai_type": ["1"], "wlt": ["1800"],
        })
        for invalid in [{"safe": "false"}, {"minWidth": -1}, {"oldest": 1}]:
            with self.assertRaises(ValueError):
                PixivSearchFilters.from_wire(invalid)

    def test_list_tags(self):
        gallery = PixivGallery(Path("."))
        row = {"id": "123", "url": "https://i.pximg.net/img-master/example.jpg",
               "tags": ["風景", "Sky", None]}
        self.assertEqual(gallery._list_items([row])[0].tags, ("風景", "Sky"))
        row.pop("tags")
        self.assertEqual(gallery._list_items([row])[0].tags, ())

    def test_preload_rating_requires_explicit_general_audience(self):
        gallery = PixivGallery(Path("."))
        row = {"id": "123", "url": "https://i.pximg.net/img-master/example.jpg"}
        for rating, eligible in [
            ({}, False), ({"xRestrict": None}, False),
            ({"xRestrict": 0}, True), ({"x_restrict": "0"}, True),
            ({"xRestrict": 1}, False), ({"x_restrict": 2}, False),
        ]:
            with self.subTest(rating=rating):
                item = gallery._list_items([{**row, **rating}])[0]
                self.assertIs(serialize(item)["preloadEligible"], eligible)


if __name__ == "__main__":
    unittest.main()
