"""Build and verify a local, versioned Pixure Windows bundle; never publishes."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import zipfile

PROJECT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT / "bridge"))
from image_organizer.core.update_checks import Asset, Distribution, Release, Version, _ARCHIVE_LIMIT, _local_zip

IDENTITY = "Pixure.Windows.Bundle.v1"
MANIFEST = "pixure-manifest.json"
DOCS = {
    "README.md": "README.md",
    "CHANGELOG.md": "CHANGELOG.md",
    "RELEASE.md": "RELEASE.md",
    "requirements.txt": "requirements.txt",
    "PixureSetup.ps1": "scripts/PixureSetup.ps1",
}
CORE = {
    "pixure.exe", "flutter_windows.dll", "data/app.so", "data/icudtl.dat",
    "data/flutter_assets/AssetManifest.bin", "data/python/pixiv_bridge.py",
}
CRT = {
    "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "msvcp140_atomic_wait.dll",
    "msvcp140_codecvt_ids.dll", "concrt140.dll", "vccorlib140.dll", "vcruntime140.dll",
    "vcruntime140_1.dll", "vcruntime140_threads.dll",
}
RUNTIME_EXTENSIONS = {".exe", ".dll", ".pyd", ".py", ".zip", "._pth", ".pth",
                      ".txt", ".md", ".rst", ".json", ".data", ".cfg", ".pem", ".pyi", ".typed", ".cat"}
ASSET_EXTENSIONS = {".bin", ".json", ".png", ".jpg", ".jpeg", ".svg", ".gif", ".webp",
                    ".otf", ".ttf", ".frag", ".z"}
FORBIDDEN = re.compile(
    r"(?:^|/)(?:__pycache__|pixiv-edge|edge-profile|profiles?|token[s]?|secrets?|"
    r"credentials?|cookies?|login data|user data|state\.json|downloads?|thumbs|\.env)(?:/|$|\.)", re.I
)
VERSION = re.compile(r"\d+\.\d+\.\d+[A-Za-z0-9.+-]*\Z")
PLAIN = re.compile(r"[A-Za-z0-9_.+/ -]+\Z")
RESERVED = re.compile(r"^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)", re.I)
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def checked_name(value: str) -> str:
    if not PLAIN.fullmatch(value) or value.startswith("/") or "//" in value:
        raise ValueError(f"unsafe archive path: {value!r}")
    for part in value.split("/"):
        if not part or part.startswith((".", " ")) or part.endswith((".", " ")) or RESERVED.match(part):
            raise ValueError(f"unsafe archive member: {value!r}")
    if FORBIDDEN.search(value):
        raise ValueError(f"private/runtime-state paths are not package members: {value!r}")
    return value


def allowed_member(name: str) -> bool:
    return (name in CORE | set(DOCS) | CRT or
            (name.startswith("data/flutter_assets/") and PurePosixPath(name).suffix.lower() in ASSET_EXTENSIONS) or
            (name.startswith("data/python/") and name.endswith(".py")) or
            (name.startswith("runtime/python/") and
             (PurePosixPath(name).suffix.lower() in RUNTIME_EXTENSIONS or
              (".dist-info/" in name and PurePosixPath(name).name in {
                  "METADATA", "RECORD", "WHEEL", "INSTALLER", "REQUESTED", "LICENSE",
              }))))


def is_link(info: os.stat_result) -> bool:
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0) & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
    )


def check_file(path: Path) -> Path:
    info = path.lstat()
    if is_link(info) or not stat.S_ISREG(info.st_mode):
        raise ValueError(f"not a plain file: {path}")
    return path


def files_under(directory: Path):
    info = directory.lstat()
    if is_link(info) or not stat.S_ISDIR(info.st_mode):
        raise ValueError(f"not a plain directory: {directory}")
    for child in sorted(directory.iterdir()):
        attrs = child.lstat()
        if is_link(attrs):
            raise ValueError(f"linked file not permitted in a bundle: {child}")
        if stat.S_ISDIR(attrs.st_mode):
            if child.name != "__pycache__":
                yield from files_under(child)
        elif stat.S_ISREG(attrs.st_mode) and child.suffix != ".pyc":
            yield child


def file_hash(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def declared_version() -> str:
    match = re.search(r"^version:\s*([^\s]+)$", (PROJECT / "pubspec.yaml").read_text(encoding="utf-8"), re.M)
    if not match or not VERSION.fullmatch(match[1]):
        raise ValueError("Invalid version in pubspec.yaml")
    return match[1]


def native_windows_version(exe: Path) -> str:
    env = dict(os.environ, PIXURE_VERSION_FILE=str(exe.absolute()))
    shell = Path(os.environ.get("WINDIR", r"C:\Windows")) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    run = subprocess.run(
        [str(shell), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
         "[Diagnostics.FileVersionInfo]::GetVersionInfo($env:PIXURE_VERSION_FILE).ProductVersion"],
        env=env, capture_output=True, text=True, timeout=12, check=True, creationflags=NO_WINDOW,
    )
    return run.stdout.strip()


def gather(release: Path, project: Path, crt: Path | None, embedded: Path | None,
           *, system_vcrt: bool = False):
    if system_vcrt and crt is not None:
        raise ValueError("choose app-local C++ files or the system C++ runtime, not both")
    if is_link(release.lstat()) or is_link((release / "data").lstat()):
        raise ValueError("release and data directories must not be linked")
    sources = {name: check_file(release / name) for name in CORE}
    for directory in ("data/python", "data/flutter_assets"):
        for path in files_under(release / directory):
            name = checked_name(path.relative_to(release).as_posix())
            if not allowed_member(name):
                raise ValueError(f"unrecognized app bundle file: {name}")
            sources[name] = path
    for name, relative in DOCS.items():
        sources[name] = check_file(project / relative)
    if crt is not None:
        if is_link(crt.lstat()) or not crt.is_dir():
            raise ValueError("select the plain official x64 Microsoft.VC143.CRT folder")
        for name in sorted(CRT):
            filename = crt / name
            if filename.is_file():
                sources[name] = check_file(filename)
        if not {"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"} <= sources.keys():
            raise ValueError("the x64 C++ redistributable set is incomplete")
    if embedded is not None:
        check_file(embedded / "python.exe")
        check_file(embedded / "LICENSE.txt")
        if not list(embedded.glob("python*._pth")) or not list(embedded.glob("python*.zip")):
            raise ValueError("supply an official Python embeddable distribution, not an installed Python tree")
        probe = subprocess.run(
            [str(embedded / "python.exe"), "-B", "-c", "import sys; assert sys.version_info >= (3,10); from PIL import Image; Image.new('RGB',(1,1)).tobytes()"],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=12, creationflags=NO_WINDOW,
        )
        if probe.returncode or not list(embedded.rglob("pillow-*.dist-info/licenses/LICENSE*")):
            raise ValueError("the embeddable distribution needs working Pillow and Pillow license files")
        for path in files_under(embedded):
            if system_vcrt and path.name.casefold() in CRT:
                # Upstream Python distributions can also carry Microsoft DLLs.
                continue
            name = checked_name("runtime/python/" + path.relative_to(embedded).as_posix())
            if not allowed_member(name):
                raise ValueError(f"unrecognized embedded Python runtime file: {name}")
            sources[name] = path
    if len({name.casefold() for name in sources}) != len(sources):
        raise ValueError("case-insensitive filename collisions are not allowed")
    return sources


def write_archive(output: Path, version: str, sources: dict[str, Path]) -> None:
    name = f"Pixure-{version}-windows-x64"
    has_crt = any(PurePosixPath(name).name.casefold() in CRT for name in sources)
    manifest = {"format": IDENTITY, "version": version,
                "msvcRuntime": "app-local" if has_crt else "system",
                "files": {key: file_hash(value) for key, value in sorted(sources.items())}}
    output.parent.mkdir(exist_ok=True, parents=True)
    with output.open("xb") as stream, zipfile.ZipFile(stream, "w", zipfile.ZIP_DEFLATED) as archive:
        def add(relative, data):
            info = zipfile.ZipInfo(name + "/" + relative, (1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = (stat.S_IFREG | 0o644) << 16
            archive.writestr(info, data, compresslevel=6)
        for relative, source in sorted(sources.items()):
            add(relative, source.read_bytes())
        add(MANIFEST, (json.dumps(manifest, indent=2) + "\n").encode("utf-8"))


def verify_archive(archive_path: Path, destination: Path | None) -> tuple[Path | None, str, int]:
    with zipfile.ZipFile(archive_path) as archive:
        entries = {}
        root = None
        for entry in archive.infolist():
            archive_name = checked_name(entry.filename)
            parent, sep, name = archive_name.partition("/")
            if (not sep or (root is not None and root != parent) or entry.is_dir() or
                entry.file_size > 192 * 1024 * 1024 or len(entries) > 12000 or
                (stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)) or
                name.casefold() in entries or (name != MANIFEST and not allowed_member(name))):
                raise ValueError(f"invalid or repeated bundle entry: {entry.filename}")
            root = parent
            entries[name.casefold()] = name
        if not root or not CORE | set(DOCS) | {MANIFEST} <= set(entries.values()):
            raise ValueError("essential entries missing from package")
        if sum(entry.file_size for entry in archive.infolist()) > 640 * 1024 * 1024:
            raise ValueError("unexpectedly large bundle")
        manifest = json.loads(archive.read(f"{root}/{MANIFEST}"))
        version = manifest.get("version")
        expected = manifest.get("files")
        if (manifest.get("format") != IDENTITY or not isinstance(version, str) or
            not VERSION.fullmatch(version) or not isinstance(expected, dict) or
            root != f"Pixure-{version}-windows-x64" or
            set(expected) != set(entries.values()) - {MANIFEST}):
            raise ValueError("manifest has wrong identity, version or file inventory")
        if (manifest.get("msvcRuntime") == "system" and
            any(PurePosixPath(name).name.casefold() in CRT for name in expected)):
            raise ValueError("bundle declares a system C++ runtime but includes C++ DLLs")
        if archive.testzip() is not None:
            raise ValueError("ZIP checksum failure")
        for name, digest in expected.items():
            if (not isinstance(digest, str) or
                hashlib.sha256(archive.read(f"{root}/{name}")).hexdigest() != digest):
                raise ValueError(f"attachment hash mismatch: {name}")
        if destination is not None:
            destination.mkdir(parents=False)
            archive.extractall(destination)
    return destination / root if destination is not None else None, version, len(expected)


_DISTRIBUTION_PLAN = "pixure-release-plan.json"


def checksum_proof(archive: Path) -> str:
    check_file(archive)
    proof = check_file(archive.with_suffix(archive.suffix + ".sha256"))
    with proof.open("rb") as stream:
        raw = stream.read(513)
    if len(raw) > 512:
        raise ValueError("detached checksum is too large")
    text = raw.decode("ascii").rstrip("\r\n")
    digest = file_hash(archive)
    if text != f"{digest}  {archive.name}":
        raise ValueError("release zip digest or filename does not match its detached checksum")
    return digest


def _proof_text(filename: str, digest: str) -> str:
    return f"{digest}  {filename}\n"


def _expected_plan(directory: Path, canonical: Distribution, version: str,
                   digest: str, files: int) -> dict:
    assets = []
    for name in (canonical.asset, canonical.checksum):
        path = check_file(directory / name)
        sha = digest if name == canonical.asset else file_hash(path)
        assets.append({
            "name": name,
            "size": path.stat().st_size,
            "digest": f"sha256:{sha}",
            "expected_browser_download_url": canonical.download_url(name),
        })
    return {
        "format": "Pixure.ReleasePlan.v1",
        "staged_only": True,
        "published": False,
        "tag_name": canonical.tag,
        "expected_release_page": canonical.page,
        "prerelease": canonical.prerelease,
        "build_version": version,
        "manifest_files": files,
        "assets": assets,
    }


def preflight_distribution(directory: Path, expected_tag: str | None = None) -> dict:
    info = directory.lstat()
    if is_link(info) or not stat.S_ISDIR(info.st_mode):
        raise ValueError("distribution must be a plain local directory")
    plan_file = check_file(directory / _DISTRIBUTION_PLAN)
    with plan_file.open("rb") as stream:
        raw = stream.read(8193)
    if len(raw) > 8192:
        raise ValueError("distribution plan is too large")
    plan = json.loads(raw)
    if not isinstance(plan, dict) or not isinstance(plan.get("build_version"), str):
        raise ValueError("invalid distribution plan")
    canonical = Distribution.for_build(plan["build_version"])
    if expected_tag is not None and expected_tag != canonical.tag:
        raise ValueError("distribution does not match the requested release tag")
    if {p.name for p in directory.iterdir()} != {canonical.asset, canonical.checksum, _DISTRIBUTION_PLAN}:
        raise ValueError("distribution folder must contain only its canonical ZIP, checksum, and local plan")

    archive = directory / canonical.asset
    if not 0 < check_file(archive).stat().st_size <= _ARCHIVE_LIMIT:
        raise ValueError("archive exceeds the update verifier size limit")
    digest = checksum_proof(archive)
    with check_file(directory / canonical.checksum).open("rb") as proof:
        if proof.read(513) != _proof_text(canonical.asset, digest).encode("ascii"):
            raise ValueError("staged checksum is not in its canonical format")
    _, actual_version, files = verify_archive(archive, None)
    if actual_version != plan["build_version"]:
        raise ValueError("distribution plan does not match the actual ZIP build")
    expected = _expected_plan(directory, canonical, actual_version, digest, files)
    if plan != expected:
        raise ValueError("distribution plan does not match the staged filenames, tag, sizes or digests")

    # The same consumer-side manifest/size bounds apply to the real staged
    # file. This is a local consistency check, not a remote signature check.
    update_version = Version.read(canonical.tag[1:])
    if update_version is None:  # for_build already enforces this.
        raise ValueError("invalid distribution tag")
    candidate = Release(canonical.tag, update_version, "",
                        Asset(canonical.asset, expected["assets"][0]["size"], digest), False)
    verified = _local_zip(str(archive.absolute()), candidate, threading.Event())
    if verified["files"] != files:
        raise ValueError("packager and update verifier disagree on the staged ZIP")
    return expected


def stage_distribution(archive: Path, output: Path, expected_tag: str | None = None) -> dict:
    archive = archive.absolute()
    output = output.absolute()
    if output.exists() or output.is_symlink():
        raise FileExistsError("choose a new distribution folder; existing files are kept")
    parent = output.parent.lstat()
    if is_link(parent) or not stat.S_ISDIR(parent.st_mode):
        raise ValueError("distribution parent must be a plain existing directory")
    if not 0 < check_file(archive).stat().st_size <= _ARCHIVE_LIMIT:
        raise ValueError("source archive exceeds the update verifier size limit")
    detached = checksum_proof(archive)
    with tempfile.TemporaryDirectory(prefix=".pixure-distribution-", dir=output.parent) as temporary:
        ready = Path(temporary) / "ready"
        ready.mkdir()
        snapshot = ready / "source-snapshot.zip"
        shutil.copyfile(check_file(archive), snapshot)
        if file_hash(snapshot) != detached:
            raise ValueError("source ZIP changed while staging")
        _, version, files = verify_archive(snapshot, None)
        if archive.name != f"Pixure-{version}-windows-x64.zip":
            raise ValueError("use the original local build ZIP, named for its full build version")
        canonical = Distribution.for_build(version)
        if expected_tag is not None and expected_tag != canonical.tag:
            raise ValueError("source build does not match the requested release tag")

        snapshot.rename(ready / canonical.asset)
        (ready / canonical.checksum).write_text(_proof_text(canonical.asset, detached), encoding="ascii", newline="\n")
        plan = _expected_plan(ready, canonical, version, detached, files)
        (ready / _DISTRIBUTION_PLAN).write_text(
            json.dumps(plan, indent=2) + "\n", encoding="utf-8", newline="\n")
        verified = preflight_distribution(ready, expected_tag=expected_tag)
        if output.exists() or output.is_symlink():
            raise FileExistsError("distribution folder appeared while staging; nothing was overwritten")
        ready.rename(output)
        return verified


def bridge_smoke(app: Path, python: Path) -> dict:
    bundled = app / "runtime/python/python.exe"
    interpreter = bundled if bundled.is_file() else python
    with tempfile.TemporaryDirectory(prefix="pixure-release-home-", dir=app.parent) as check_home:
        home = Path(check_home)
        script = app / "data/python/pixiv_bridge.py"
        result = subprocess.run(
            [str(interpreter), "-X", "utf8", "-B", "-u", str(script)],
            input='{"id":0,"op":"hello"}\n', encoding="utf-8",
            capture_output=True, timeout=12, cwd=app,
            env={**os.environ, "IMAGE_ORGANIZER_HOME": str(home)}, creationflags=NO_WINDOW,
        )
        if result.returncode or not result.stdout:
            raise ValueError("packaged bridge did not start; verify Python and Pillow")
        message = json.loads(result.stdout)
        hello = message.get("result", {})
        if message.get("id") != 0 or hello.get("version") != 1 or hello.get("downloadRoot") != str(home / "pixiv"):
            raise ValueError("packaged bridge handshake disagrees with the release")
        return {"protocol": hello["version"], "edge": hello.get("checks", {}).get("edge")}


def main() -> None:
    args = argparse.ArgumentParser(description=__doc__)
    sub = args.add_subparsers(dest="command", required=True)
    build = sub.add_parser("package")
    build.add_argument("--release", type=Path, required=True)
    build.add_argument("--output", type=Path, required=True)
    build.add_argument("--version", default=declared_version())
    build.add_argument("--vcrt", type=Path, help="optional, authorized official x64 Microsoft.VC143.CRT folder")
    build.add_argument("--embedded-python", type=Path, help="optional, licensed app-local embeddable Python with Pillow")
    build.add_argument("--system-vcrt", action="store_true",
                       help="exclude Microsoft C++ runtime DLLs even when upstream Python includes them")
    verify = sub.add_parser("verify")
    verify.add_argument("--archive", type=Path, required=True)
    verify.add_argument("--extract-to", type=Path, required=True, help="a new directory")
    verify.add_argument("--python", type=Path, default=Path(sys.executable))
    stage = sub.add_parser("stage-distribution", help="produce canonical local attachments; never uploads")
    stage.add_argument("--archive", type=Path, required=True, help="local full-build ZIP with its original checksum")
    stage.add_argument("--output-directory", type=Path, required=True, help="a new local directory")
    stage.add_argument("--expected-tag", help="reject a release tag that does not match the source build")
    preflight = sub.add_parser("preflight-distribution", help="recheck a staged publication folder offline")
    preflight.add_argument("--directory", type=Path, required=True)
    preflight.add_argument("--expected-tag")
    parsed = args.parse_args()
    if parsed.command == "package":
        release = parsed.release.absolute()
        if not VERSION.fullmatch(parsed.version) or native_windows_version(release / "pixure.exe") != parsed.version:
            raise ValueError("exe version must match the expected release version")
        output = parsed.output.absolute()
        sources = gather(release, PROJECT, parsed.vcrt, parsed.embedded_python,
                         system_vcrt=parsed.system_vcrt)
        write_archive(output, parsed.version, sources)
        checksum = file_hash(output)
        hash_path = output.with_suffix(output.suffix + ".sha256")
        with hash_path.open("x", encoding="utf-8", newline="\n") as proof:
            proof.write(f"{checksum}  {output.name}\n")
        print(json.dumps({"version": parsed.version, "zip": str(output), "sha256": checksum, "files": len(sources)}))
    elif parsed.command == "stage-distribution":
        print(json.dumps(stage_distribution(parsed.archive, parsed.output_directory, parsed.expected_tag)))
    elif parsed.command == "preflight-distribution":
        print(json.dumps(preflight_distribution(parsed.directory, parsed.expected_tag)))
    else:
        archive_path = parsed.archive.absolute()
        checksum_proof(archive_path)
        app, version, files = verify_archive(archive_path, parsed.extract_to.absolute())
        if app is None or native_windows_version(app / "pixure.exe") != version:
            raise ValueError("extracted Windows executable has wrong version")
        verified = bridge_smoke(app, parsed.python.absolute())
        print(json.dumps({"version": version, "files": files, "sha256": file_hash(archive_path),
                          "extract": str(app), **verified}))


if __name__ == "__main__":
    main()
