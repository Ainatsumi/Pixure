import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from scripts import release
from bridge.image_organizer.config import default_home


class ReleaseBundleTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="pixure-release-regression-")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.version = "0.1.0-beta.9.1+17"
        self.name = f"Pixure-{self.version}-windows-x64"

    def fixture(self):
        return {name: self.write(name, name.encode()) for name in release.CORE | set(release.DOCS)}

    def write(self, name, data):
        path = self.home/"source"/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def test_identical_sources_create_identical_archives_and_valid_inventory(self):
        files = self.fixture()
        first, second = self.home/"first.zip", self.home/"second.zip"
        release.write_archive(first, self.version, files)
        release.write_archive(second, self.version, dict(reversed(list(files.items()))))
        self.assertEqual(release.file_hash(first), release.file_hash(second))
        app, version, count = release.verify_archive(first, self.home/"unpacked")
        self.assertEqual(version, self.version)
        self.assertEqual(count, len(files))
        self.assertEqual((app/"data/app.so").read_bytes(), b"data/app.so")
        with self.assertRaises(FileExistsError):
            release.verify_archive(first, self.home/"unpacked")

    def test_tampered_attachment_is_rejected_before_extraction(self):
        good, bad = self.home/"good.zip", self.home/"bad.zip"
        release.write_archive(good, self.version, self.fixture())
        with zipfile.ZipFile(good) as original, zipfile.ZipFile(bad, "w") as altered:
            for name in original.namelist():
                payload = b"x" if name.endswith("/data/app.so") else original.read(name)
                altered.writestr(name, payload)
        with self.assertRaisesRegex(ValueError, "attachment hash mismatch"):
            release.verify_archive(bad, self.home/"extracted")
        self.assertFalse((self.home/"extracted").exists())

    def test_traversal_and_private_data_are_rejected_before_extraction(self):
        for illegal in (
            "pixure/../touched", "pixure/data/python/.env", "pixure/Edge-profile/Preferences",
            "pixure/C:/outside", "pixure/data/con.txt", "pixure/data/a. /x",
        ):
            archive = self.home/"invalid.zip"
            with zipfile.ZipFile(archive, "w") as listing:
                listing.writestr(illegal, "content")
            with self.assertRaises(ValueError, msg=illegal):
                release.verify_archive(archive, self.home/"extracted")
            self.assertFalse((self.home/"extracted").exists())

    def test_windows_case_collision_rejected(self):
        archive = self.home/"collision.zip"
        with zipfile.ZipFile(archive,"w") as listing:
            listing.writestr(self.name+"/pixure.exe", b"first")
            listing.writestr(self.name+"/Pixure.exe", b"second")
        with self.assertRaises(ValueError):
            release.verify_archive(archive, self.home/"extracted")

    def test_current_state_code_allowed_but_not_runtime_state(self):
        self.assertTrue(release.allowed_member("data/python/image_organizer/core/state.py"))
        self.assertEqual(release.checked_name("data/python/image_organizer/core/state.py"),
                         "data/python/image_organizer/core/state.py")
        self.assertFalse(release.allowed_member("data/python/credentials.json"))
        with self.assertRaises(ValueError):
            release.checked_name("data/python/credentials.json")

    def test_system_runtime_package_excludes_upstream_msvc_dlls(self):
        from types import SimpleNamespace
        sources = self.fixture()
        for relative, filename in release.DOCS.items():
            self.write(filename, sources[relative].read_bytes())
        stage = self.home / "source"
        embedded = self.home / "embed"
        embedded.mkdir()
        for name in ("python.exe", "LICENSE.txt", "python314._pth", "python314.zip",
                     "VCRUNTIME140_1.DLL"):
            (embedded / name).write_bytes(b"fixture")
        provenance = embedded / "packages/pillow-13.0.0.dist-info/licenses/LICENSE"
        provenance.parent.mkdir(parents=True)
        provenance.write_bytes(b"fixture license")
        with patch.object(release.subprocess, "run", return_value=SimpleNamespace(returncode=0)):
            result = release.gather(stage, stage, None, embedded, system_vcrt=True)
        self.assertIn("runtime/python/python.exe", result)
        self.assertNotIn("runtime/python/VCRUNTIME140_1.DLL", result)

    def test_native_bundle_has_no_user_data_by_default(self):
        runtime_home = str(self.home/"isolation")
        with patch.dict("os.environ", {"IMAGE_ORGANIZER_HOME":runtime_home}):
            self.assertEqual(default_home(), Path(runtime_home))
        self.assertFalse(Path(runtime_home).exists())


if __name__ == "__main__":
    unittest.main()
