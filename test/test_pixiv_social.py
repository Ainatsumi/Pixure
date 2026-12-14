"""Read-only fixtures for profile writes and the recommendation stream."""

from contextlib import nullcontext
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock
from urllib.parse import parse_qs

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from image_organizer.core.pixiv_gallery import PixivGallery


class SocialTest(unittest.TestCase):
    def setUp(self):
        self.gallery = PixivGallery(Path("."))
        self.gallery._list_tab = lambda *_: nullcontext(None)
        self.gallery._own_user = lambda _: "101"
        self.gallery._list_json = Mock()

    def test_follow_writes_and_rechecks(self):
        for scope in ["public", "private", None]:
            adding = scope is not None
            self.gallery._profile = Mock(side_effect=[{"followed": not adding}, {"followed": adding}])
            self.gallery._list_json.reset_mock()
            self.gallery._list_json.side_effect = OSError("response lost")
            self.assertEqual(self.gallery.set_follow("123", "101", scope)["followed"], adding)
            self.gallery._list_json.assert_called_once()
            call = self.gallery._list_json.call_args
            payload = parse_qs(call.kwargs["bookmark_post"][1])
            if adding:
                self.assertEqual(payload["restrict"], ["1" if scope == "private" else "0"])
                self.assertEqual(payload["user_id"], ["123"])
            else:
                self.assertEqual(payload["id"], ["123"])
                self.assertEqual(payload["mode"], ["del"])

    def test_owner_change_and_repeat_never_write(self):
        with self.assertRaises(ValueError):
            self.gallery.set_follow("123", "202", "public")
        self.gallery._profile = Mock(return_value={"followed": True})
        self.gallery.set_follow("123", "101", "private")
        self.gallery._list_json.assert_not_called()

    def test_unconfirmed_change_is_an_error(self):
        self.gallery._profile = Mock(return_value={"followed": False})
        with self.assertRaises(OSError):
            self.gallery.set_follow("123", "101", "private")

    def test_only_ranked_recommendations_in_order(self):
        self.gallery._list_json.return_value = {"body": {
            "recommendedIllusts": [{"illustId": n} for n in (2, 1, 2, 4)],
            "thumbnails": {"illust": [{"id": n, "url": "https://i.pximg.net/a.jpg"}
                                      for n in (1, 2, 3)]},
        }}
        self.assertEqual([i.work_id for i in self.gallery._recommendations(None)], ["2", "1"])


if __name__ == "__main__":
    unittest.main()
