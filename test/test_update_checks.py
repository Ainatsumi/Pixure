"""Release metadata and package checks use inert ZIPs and loopback only."""
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import stat
import sys
from tempfile import TemporaryDirectory
import threading
import unittest
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from image_organizer.core import update_checks as updates
from image_organizer.core.network_routes import NetworkRoute, using_route

CURRENT = "0.1.0-beta.12+23"
NEW = "0.1.0-beta.13"
TAG = f"v{NEW}"


def bundle(version=f"{NEW}+250", *, unsafe=None, corrupt_file=False):
    root = f"Pixure-{version}-windows-x64"
    files = {name: f"inert fixture never executed: {name}".encode() for name in updates._REQUIRED}
    metadata = {
        "format": "Pixure.Windows.Bundle.v1", "version": version,
        "files": {f: sha256(data).hexdigest() for f, data in files.items()},
    }
    if corrupt_file:
        files["pixure.exe"] += b"unexpected"
    data = io.BytesIO()
    with ZipFile(data, "w") as zip:
        for name, content in sorted(files.items()):
            zip.writestr(f"{root}/{name}", content)
        zip.writestr(f"{root}/pixure-manifest.json", json.dumps(metadata))
        if unsafe == "traversal":
            zip.writestr(f"{root}/../other.txt", b"never written")
        if unsafe == "case":
            zip.writestr(f"{root}/PIXURE.EXE", b"never written")
        if unsafe == "link":
            entry = ZipInfo(f"{root}/link.txt")
            entry.create_system = 3
            entry.external_attr = (stat.S_IFLNK | 0o777) << 16
            zip.writestr(entry, "inert link metadata")
    return data.getvalue()


def release(version=NEW, *, zip=None, digest=True, draft=False, preview=None):
    tag = f"v{version}"
    name = f"Pixure-{version}-windows-x64.zip"
    raw = zip if zip is not None else bundle()
    return {
        "html_url": f"https://github.com/Ainatsumi/Pixure/releases/tag/{tag}",
        "tag_name": tag, "draft": draft,
        "prerelease": "-" in version if preview is None else preview,
        "immutable": True, "body": "Test notes only",
        "assets": [{
            "name": name, "state": "uploaded", "size": len(raw),
            "browser_download_url": f"https://github.com/Ainatsumi/Pixure/releases/download/{tag}/{name}",
            "digest": "sha256:" + sha256(raw).hexdigest() if digest else None,
        }],
    }


@contextmanager
def fixture(rows, *, reject=None, more=False):
    calls = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            calls.append((self.path, self.headers.get("Cookie"), self.headers.get("Authorization")))
            payload = json.dumps(rows).encode("utf-8")
            self.send_response(reject or 200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            if reject == 302:
                self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/must-not-follow")
            if reject == 403:
                self.send_header("X-RateLimit-Remaining", "0")
            if more:
                self.send_header("Link", '<http://127.0.0.1:1/untrusted-path>; rel="next"')
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        worker = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .04})
        worker.start()
        try:
            local = f"http://127.0.0.1:{server.server_port}/releases"
            with patch.object(updates, "_API", local), using_route(NetworkRoute("direct")):
                yield calls
        finally:
            server.shutdown()
            worker.join(2)


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.stop = threading.Event()
        self.session = updates.Updates()
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name)

    def candidate(self, raw=None):
        data = bundle() if raw is None else raw
        with fixture([release(zip=data)]) as calls:
            report = self.session.check(CURRENT, True, self.stop)
        self.assertEqual([("/releases?per_page=100&page=1", None, None)], calls)
        self.assertEqual(report["status"], "update")
        path = self.home / "chosen.zip"
        path.write_bytes(data)
        return path

    def test_semver_order_beta_9_2_beta_10_rc_final_and_build_metadata(self):
        names = ("0.1.0-beta.9.2", "0.1.0-beta.10", "0.1.0-beta.12+22",
                 "0.1.0-rc.1", "0.1.0", "1.0.0-beta.1")
        order = [updates.Version.read(v).order for v in names]
        self.assertEqual(order, sorted(order))
        self.assertEqual(updates.Version.read("0.1.0-beta.12+23").order,
                         updates.Version.read("0.1.0-beta.12").order)
        for invalid in ("0.1.0-beta.01", " 0.1.0", "v0.1.0", "1.0.0-rc", "1.0.0-rc.1\n2.0", None):
            self.assertIsNone(updates.Version.read(invalid))

    def test_stable_choice_preview_opt_in_and_no_false_upgrade_on_build_number(self):
        rows = [release("0.1.0"), release("1.0.0-beta.9.2"),
                release("1.0.0-beta.10"), release("1.0.0-rc.1"),
                release("9.0.0", draft=True), release("8.0.0-beta.9", preview=False)]
        with fixture(rows):
            stable = self.session.check(CURRENT, False, self.stop)
            preview = self.session.check(CURRENT, True, self.stop)
        self.assertEqual(stable["release"]["tag"], "v0.1.0")
        self.assertEqual(preview["release"]["tag"], "v1.0.0-rc.1")
        with fixture([release("0.1.0-beta.12")]):
            self.assertEqual(self.session.check(CURRENT, True, self.stop)["status"], "current")
            self.assertEqual(self.session.check(CURRENT, False, self.stop)["status"], "noRelease")

    def test_catalog_refuses_redirects_and_does_not_keep_stale_candidates(self):
        path = self.candidate()
        with fixture([], reject=302) as calls:
            with self.assertRaises(updates.UpdateCheckError) as error:
                self.session.check(CURRENT, True, self.stop)
        self.assertEqual(error.exception.code, "checkFailed")
        self.assertEqual(len(calls), 1)
        with self.assertRaises(updates.UpdateCheckError) as error:
            self.session.verify(str(path), TAG, self.stop)
        self.assertEqual(error.exception.code, "checkAgain")
        with fixture([], reject=403):
            with self.assertRaises(updates.UpdateCheckError) as error:
                self.session.check(CURRENT, True, self.stop)
        self.assertEqual(error.exception.code, "rateLimited")

    def test_catalog_four_way_conditions_refuse_incomplete_and_foreign_metadata(self):
        with fixture([], more=True) as calls:
            self.assertEqual(self.session.check(CURRENT, True, self.stop)["status"], "incomplete")
        self.assertEqual([row[0] for row in calls],
                         ["/releases?per_page=100&page=1", "/releases?per_page=100&page=2"])
        foreign = release("1.0.0")
        foreign["html_url"] = "https://untrusted.test/not-a-project-release"
        redirected = release()
        redirected["assets"][0]["browser_download_url"] = "https://untrusted.test/unrelated.zip"
        with fixture([foreign, redirected]):
            report = self.session.check(CURRENT, True, self.stop)
        self.assertEqual(report["release"]["tag"], TAG)
        self.assertIsNone(report["release"]["asset"])
        missing = release(digest=False)
        with fixture([missing]):
            report = self.session.check(CURRENT, True, self.stop)
        self.assertFalse(report["release"]["asset"]["checkable"])
        self.assertNotIn("digest", report["release"]["asset"])

    def test_official_fixture_verifies_without_extracting_touching_or_running(self):
        old = self.home / "old.exe"
        old.write_bytes(b"existing program sentinel")
        results = self.home / "profile"
        results.mkdir()
        marker = results / "settings.json"
        marker.write_text("existing settings", encoding="utf-8")
        path = self.candidate()
        before = {item: item.read_bytes() for item in self.home.rglob("*") if item.is_file()}
        report = self.session.verify(str(path), TAG, self.stop)
        self.assertEqual(report["files"], len(updates._REQUIRED))
        self.assertEqual(report["sha256"], sha256(path.read_bytes()).hexdigest())
        after = {item: item.read_bytes() for item in self.home.rglob("*") if item.is_file()}
        self.assertEqual(before, after)

    def test_wrong_length_digest_tag_cancel_and_wrong_manifest_fail_closed(self):
        path = self.candidate()
        data = path.read_bytes()
        for payload, code in ((data[:-1], "wrongSize"),
                              (bytes([data[0] ^ 1]) + data[1:], "wrongDigest")):
            path.write_bytes(payload)
            with self.assertRaises(updates.UpdateCheckError) as failure:
                self.session.verify(str(path), TAG, self.stop)
            self.assertEqual(failure.exception.code, code)
        with self.assertRaises(updates.UpdateCheckError) as failure:
            self.session.verify(str(path), "v1.0.0", self.stop)
        self.assertEqual(failure.exception.code, "checkAgain")
        wrong_manifest = self.candidate(bundle("0.1.0-beta.11+250"))
        with self.assertRaises(updates.UpdateCheckError) as failure:
            self.session.verify(str(wrong_manifest), TAG, self.stop)
        self.assertEqual(failure.exception.code, "invalidBundle")
        self.stop.set()
        with self.assertRaises(InterruptedError):
            self.session.verify(str(wrong_manifest), TAG, self.stop)

    def test_unsafe_or_inconsistent_zip_paths_never_extract(self):
        for raw in (bundle(unsafe="traversal"), bundle(unsafe="case"),
                    bundle(unsafe="link"), bundle(corrupt_file=True),
                    b"an officially digested file that is not a ZIP"):
            with self.subTest(size=len(raw)):
                path = self.candidate(raw)
                before = {item.name for item in self.home.iterdir()}
                with self.assertRaises(updates.UpdateCheckError) as failure:
                    self.session.verify(str(path), TAG, self.stop)
                self.assertEqual(failure.exception.code, "invalidBundle")
                self.assertEqual(before, {item.name for item in self.home.iterdir()})
