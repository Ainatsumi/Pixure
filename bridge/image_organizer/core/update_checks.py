"""Explicit, read-only update inspection for the project's public GitHub releases."""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import hmac
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import stat
import time
import zlib
from unicodedata import category
from urllib.error import HTTPError
from urllib.request import Request
from zipfile import BadZipFile, LargeZipFile, ZipFile, ZIP_DEFLATED, ZIP_STORED

from .network_routes import open_network

_REPOSITORY = "https://github.com/Ainatsumi/Pixure"
_API = "https://api.github.com/repos/Ainatsumi/Pixure/releases"
_SEMVER = re.compile(
    r"(0|[1-9][0-9]{0,6})\.(0|[1-9][0-9]{0,6})\.(0|[1-9][0-9]{0,6})"
    r"(?:-(alpha|beta|rc)((?:\.(?:0|[1-9][0-9]{0,6})){1,4}))?"
    r"(?:\+([A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*))?",
    re.ASCII,
)
_STAGE = {"alpha": 0, "beta": 1, "rc": 2, None: 3}
_SHA256 = re.compile(r"[0-9a-f]{64}", re.ASCII)
_PAGE_LIMIT = 100
_CATALOG_LIMIT = 4 * 1024 * 1024
_ARCHIVE_LIMIT = 128 * 1024 * 1024
_UNPACKED_LIMIT = 384 * 1024 * 1024
_MANIFEST_LIMIT = 512 * 1024
_FILE_LIMIT = 4096
_CHUNK = 256 * 1024
_VALID_FOR = 30 * 60
_MANIFEST = "pixure-manifest.json"
_IDENTITY = "Pixure.Windows.Bundle.v1"
_REQUIRED = frozenset({
    "pixure.exe", "flutter_windows.dll", "data/app.so", "data/icudtl.dat",
    "data/flutter_assets/AssetManifest.bin", "data/python/pixiv_bridge.py",
})
_SAFE_PART = re.compile(r"[A-Za-z0-9_+.-][A-Za-z0-9_+ .-]*", re.ASCII)
_RESERVED = re.compile(r"^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)", re.I)


class UpdateCheckError(OSError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class Version:
    text: str
    order: tuple
    prerelease: bool

    @classmethod
    def read(cls, value) -> Version | None:
        if not isinstance(value, str) or len(value) > 68 or not (match := _SEMVER.fullmatch(value)):
            return None
        core = tuple(int(part) for part in match.group(1, 2, 3))
        stage = match[4]
        identifiers = tuple(int(part) for part in match[5][1:].split(".")) if stage else ()
        return cls(value, (*core, _STAGE[stage], identifiers), stage is not None)


@dataclass(frozen=True)
class Distribution:
    tag: str
    asset: str
    prerelease: bool

    @classmethod
    def for_build(cls, value: str) -> Distribution:
        build = Version.read(value)
        if build is None:
            raise ValueError("invalid Pixure distribution version")
        public = build.text.split("+", 1)[0]
        return cls(f"v{public}", f"Pixure-{public}-windows-x64.zip", build.prerelease)

    @property
    def checksum(self) -> str:
        return self.asset + ".sha256"

    @property
    def page(self) -> str:
        return f"{_REPOSITORY}/releases/tag/{self.tag}"

    def download_url(self, name: str) -> str:
        if name not in (self.asset, self.checksum):
            raise ValueError("unexpected Pixure distribution attachment name")
        return f"{_REPOSITORY}/releases/download/{self.tag}/{name}"


@dataclass(frozen=True)
class Asset:
    name: str
    size: int
    digest: str | None

    def wire(self) -> dict:
        # The expected digest stays in the bridge session. Never accept a
        # caller-supplied expected digest or allow it to direct network I/O.
        return {"name": self.name, "size": self.size, "checkable": self.digest is not None}


@dataclass(frozen=True)
class Release:
    tag: str
    version: Version
    notes: str
    asset: Asset | None
    immutable: bool

    def wire(self) -> dict:
        return {
            "tag": self.tag,
            "version": self.version.text,
            "prerelease": self.version.prerelease,
            "notes": self.notes,
            "asset": self.asset.wire() if self.asset else None,
            "immutable": self.immutable,
        }


def _notes(value) -> str:
    if not isinstance(value, str):
        return ""
    # Release prose is display-only, with no markup rendering or link handling.
    clipped = value[:4800]
    plain = "".join(ch for ch in clipped if ch == "\n" or not category(ch).startswith("C"))
    return plain.strip() + ("\n…" if len(value) > len(clipped) else "")


def _asset(items, tag: str, version: Version) -> Asset | None:
    if not isinstance(items, list):
        return None
    canonical = Distribution.for_build(version.text)
    if canonical.tag != tag:
        return None
    expected = canonical.asset
    matches = [item for item in items if isinstance(item, dict) and item.get("name") == expected]
    if len(matches) != 1:
        return None
    item = matches[0]
    size, state = item.get("size"), item.get("state")
    if item.get("browser_download_url") != canonical.download_url(expected) or state != "uploaded":
        return None
    if type(size) is not int or not 0 < size <= _ARCHIVE_LIMIT:
        return None
    digest = item.get("digest")
    correct = digest[7:] if isinstance(digest, str) and digest.startswith("sha256:") else ""
    return Asset(expected, size, correct if _SHA256.fullmatch(correct) else None)


def _read_release(row) -> Release | None:
    if not isinstance(row, dict) or row.get("draft") is not False:
        return None
    tag = row.get("tag_name")
    if not isinstance(tag, str) or not tag.startswith("v") or "+" in tag:
        return None
    version = Version.read(tag[1:])
    if version is None or row.get("prerelease") is not version.prerelease:
        return None
    if row.get("html_url") != Distribution.for_build(version.text).page:
        return None
    return Release(tag, version, _notes(row.get("body")), _asset(row.get("assets"), tag, version),
                   row.get("immutable") is True)


def _cancel(cancel):
    if cancel.is_set():
        raise InterruptedError("已取消更新检查。")


def _read_page(page: int, cancel) -> tuple[list, bool]:
    _cancel(cancel)
    request = Request(
        f"{_API}?per_page={_PAGE_LIMIT}&page={page}",
        headers={"Accept": "application/vnd.github+json", "User-Agent": "Pixure Update Check"},
    )
    try:
        with open_network(request, timeout=7, anonymous=True) as response:
            if response.status != 200 or response.headers.get_content_type() != "application/json":
                raise ValueError
            deadline = time.monotonic() + 12
            body = bytearray()
            while part := response.read1(min(_CHUNK, _CATALOG_LIMIT - len(body) + 1)):
                _cancel(cancel)
                body.extend(part)
                if len(body) > _CATALOG_LIMIT or time.monotonic() > deadline:
                    raise ValueError
            next_page = 'rel="next"' in response.headers.get("Link", "")
        _cancel(cancel)
        if len(body) > _CATALOG_LIMIT:
            raise ValueError
        items = json.loads(body)
        if not isinstance(items, list) or len(items) > _PAGE_LIMIT:
            raise ValueError
        return items, next_page
    except InterruptedError:
        raise
    except HTTPError as error:
        code = error.code
        limited = code == 429 or (code == 403 and error.headers.get("X-RateLimit-Remaining") == "0")
        error.close()
        if limited:
            raise UpdateCheckError("rateLimited", "GitHub 查询次数暂时用完，请稍后再试。") from None
        raise UpdateCheckError("checkFailed", "GitHub 暂未提供可用的发布列表。") from None
    except (OSError, ValueError, HTTPException):
        raise UpdateCheckError("checkFailed", "无法读取官方发布列表，请检查网络后重试。") from None


def _scan_catalog(include_preview: bool, cancel) -> tuple[Release | None, bool]:
    selected = None
    seen = set()
    next_page = False
    for page in (1, 2):
        rows, next_page = _read_page(page, cancel)
        for row in rows:
            candidate = _read_release(row)
            if candidate is None or (candidate.version.prerelease and not include_preview):
                continue
            if candidate.tag in seen:
                raise UpdateCheckError("checkFailed", "发布列表有重复版本，请稍后重试。")
            seen.add(candidate.tag)
            if selected is None or candidate.version.order > selected.version.order:
                selected = candidate
        if not next_page:
            break
    return selected, not next_page


def _archive_error() -> UpdateCheckError:
    return UpdateCheckError("invalidBundle", "ZIP 不是可核验的 Pixure Windows x64 安装包。")


def _sha(stream, cancel, limit: int) -> tuple[str, int]:
    digest = hashlib.sha256()
    count = 0
    while chunk := stream.read(_CHUNK):
        _cancel(cancel)
        count += len(chunk)
        if count > limit:
            raise _archive_error()
        digest.update(chunk)
    return digest.hexdigest(), count


def _packaged_inventory(file, selected: Release, cancel) -> int:
    with ZipFile(file) as archive:
        entries = archive.infolist()
        if not 1 <= len(entries) <= _FILE_LIMIT:
            raise _archive_error()
        lookup = {}
        folded = set()
        total = 0
        root = None
        for entry in entries:
            original = entry.orig_filename
            parts = original.split("/")
            if (len(original) > 400 or len(parts) < 2 or original != entry.filename or
                    any(not _SAFE_PART.fullmatch(segment) or segment.startswith(".") or
                        segment.endswith((".", " ")) or _RESERVED.match(segment) for segment in parts) or
                    entry.flag_bits & 1 or entry.compress_type not in (ZIP_DEFLATED, ZIP_STORED) or
                    stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)):
                raise _archive_error()
            first, relative = parts[0], "/".join(parts[1:])
            if (root is not None and root != first) or relative.casefold() in folded:
                raise _archive_error()
            root = first
            folded.add(relative.casefold())
            lookup[relative] = entry
            total += entry.file_size
            if total > _UNPACKED_LIMIT:
                raise _archive_error()
        if not _REQUIRED.issubset(lookup) or _MANIFEST not in lookup:
            raise _archive_error()
        manifest_entry = lookup.pop(_MANIFEST)
        if manifest_entry.file_size > _MANIFEST_LIMIT:
            raise _archive_error()
        with archive.open(manifest_entry) as stream:
            manifest = json.loads(stream.read(_MANIFEST_LIMIT + 1))
        if not isinstance(manifest, dict):
            raise _archive_error()
        version = Version.read(manifest.get("version"))
        inventory = manifest.get("files")
        if (manifest.get("format") != _IDENTITY or version is None or
                version.order != selected.version.order or root != f"Pixure-{version.text}-windows-x64" or
                not isinstance(inventory, dict) or set(inventory) != set(lookup)):
            raise _archive_error()
        for name, entry in lookup.items():
            expected = inventory[name]
            if not isinstance(expected, str) or not _SHA256.fullmatch(expected):
                raise _archive_error()
            with archive.open(entry) as stream:
                digest, count = _sha(stream, cancel, entry.file_size)
            if count != entry.file_size or not hmac.compare_digest(digest, expected):
                raise _archive_error()
        return len(lookup)


def _local_zip(raw_path, selected: Release, cancel) -> dict:
    _cancel(cancel)
    asset = selected.asset
    if asset is None or asset.digest is None:
        raise UpdateCheckError("noDigest", "这个发布没有可用的官方附件摘要。")
    if (not isinstance(raw_path, str) or not 1 <= len(raw_path) <= 32767 or
            raw_path.startswith(("\\\\", "//"))):
        raise UpdateCheckError("fileUnavailable", "请选择一个本地 ZIP 普通文件。")
    path = Path(raw_path)
    if not path.is_absolute() or path.suffix.lower() != ".zip":
        raise UpdateCheckError("fileUnavailable", "请选择一个本地 ZIP 普通文件。")
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or getattr(info, "st_file_attributes", 0) & 0x400:
            raise UpdateCheckError("fileUnavailable", "不检查链接或云端占位文件，请保存到本地后重试。")
        resolved = path.resolve(strict=True)
        if str(resolved).startswith(("\\\\", "//")):
            raise UpdateCheckError("fileUnavailable", "请选择本机的 ZIP，而不是网络共享文件。")
        with resolved.open("rb") as file:
            before = os.fstat(file.fileno())
            if not stat.S_ISREG(before.st_mode) or not os.path.samestat(info, before):
                raise UpdateCheckError("fileUnavailable", "文件已更换，请重新选择。")
            if before.st_size != asset.size:
                raise UpdateCheckError("wrongSize", "文件大小与官方附件不同，未通过核验。")
            digest, count = _sha(file, cancel, asset.size)
            if count != asset.size or not hmac.compare_digest(digest, asset.digest):
                raise UpdateCheckError("wrongDigest", "文件的 SHA-256 与官方附件不同，未通过核验。")
            members = _packaged_inventory(file, selected, cancel)
            after = os.fstat(file.fileno())
            if before.st_size != after.st_size or before.st_mtime_ns != after.st_mtime_ns:
                raise UpdateCheckError("fileUnavailable", "核验期间文件被修改，请重新选择。")
            return {"files": members, "sha256": digest}
    except (InterruptedError, UpdateCheckError):
        raise
    except (BadZipFile, LargeZipFile, ValueError, NotImplementedError, RuntimeError, EOFError, zlib.error):
        raise _archive_error() from None
    except OSError:
        raise UpdateCheckError("fileUnavailable", "无法读取 ZIP，本机现有版本没有改变。") from None


class Updates:
    """One bridge worker owns the freshly checked candidate; no on-disk writes."""

    def __init__(self):
        self._candidate = None
        self._checked_at = 0.0

    def check(self, current, include_preview, cancel) -> dict:
        self._candidate = None
        version = Version.read(current)
        if version is None or type(include_preview) is not bool:
            raise UpdateCheckError("checkFailed", "无法识别本机版本或更新通道。")
        result, complete = _scan_catalog(include_preview, cancel)
        _cancel(cancel)
        if not complete:
            return {"status": "incomplete", "release": None}
        if result is None:
            return {"status": "noRelease", "release": None}
        if result.version.order <= version.order:
            return {"status": "current", "release": result.wire()}
        self._candidate = result
        self._checked_at = time.monotonic()
        return {"status": "update", "release": result.wire()}

    def verify(self, raw_path, expected_tag, cancel) -> dict:
        candidate = self._candidate
        if (candidate is None or expected_tag != candidate.tag or
                time.monotonic() - self._checked_at > _VALID_FOR):
            raise UpdateCheckError("checkAgain", "请先重新检查所选版本，再核验 ZIP。")
        return _local_zip(raw_path, candidate, cancel)
