"""Only the app's direct hashed preview files participate in the disk cache."""

from collections import Counter
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import stat
from tempfile import NamedTemporaryFile
import threading
import time

MIB = 1024 * 1024
DEFAULT_LIMIT = 1024 * MIB
MIN_LIMIT = 64 * MIB
MAX_LIMIT = 8 * 1024 * MIB
_LAYOUT = {
    "pixiv": ("pixiv", re.compile(r"[0-9a-f]{64}")),
    "original": ("pixiv-original", re.compile(r"[0-9a-f]{64}")),
    "ugoira": ("ugoira", re.compile(r"[0-9a-f]{64}")),
    "local": ("flutter-local", re.compile(r"[0-9a-f]{64}\.png")),
}
_REPARSE = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)


def _plain(info):
    return not stat.S_ISLNK(info.st_mode) and not (
        getattr(info, "st_file_attributes", 0) & _REPARSE
    )


class PreviewCache:
    def __init__(self, home: Path):
        self.home = Path(os.path.abspath(home))
        self._sidecar = self.home / "pixure_flutter" / "cache-policy.json"
        self._lock = threading.RLock()
        self._entries = None
        self._total = 0
        self._active = Counter()
        self._leases = {}
        self._accessed = {}
        self._timer = None
        self._closed = False
        self.limit = DEFAULT_LIMIT
        try:
            if self._safe_directory(self._sidecar.parent):
                self._regular(self._sidecar)
                data = json.loads(self._sidecar.read_text(encoding="utf-8"))
                if type(data.get("limit")) is int and MIN_LIMIT <= data["limit"] <= MAX_LIMIT:
                    self.limit = data["limit"]
        except (OSError, ValueError, AttributeError):
            pass

    @property
    def roots(self):
        return tuple(self.path(category, "") for category in _LAYOUT)

    def path(self, category, name):
        return self.home / "thumbs" / _LAYOUT[category][0] / name

    def _safe_directory(self, directory, *, create=False):
        relative = directory.relative_to(self.home)
        parent = self.home
        for index, component in enumerate(("", *relative.parts)):
            if index:
                parent /= component
            if create:
                parent.mkdir(parents=index == 0, exist_ok=True)
            info = parent.lstat()
            if not (_plain(info) and stat.S_ISDIR(info.st_mode)):
                raise OSError("缓存目录不可用或是链接，已跳过。")
        return True

    @staticmethod
    def _regular(path):
        info = path.lstat()
        if not (_plain(info) and stat.S_ISREG(info.st_mode) and info.st_nlink == 1):
            raise OSError("不是 Pixure 的普通缓存文件。")
        return info

    def _scan(self):
        entries = {}
        for category, (_, pattern) in _LAYOUT.items():
            directory = self.path(category, "")
            try:
                self._safe_directory(directory)
                for path in directory.iterdir():
                    if not pattern.fullmatch(path.name):
                        continue
                    try:
                        info = self._regular(path)
                        entries[path] = (category, info.st_size, self._accessed.get(path, info.st_mtime_ns))
                    except OSError:
                        continue
            except OSError:
                continue
        self._entries = entries
        self._accessed = {p: self._accessed[p] for p in entries.keys() & self._accessed.keys()}
        self._total = sum(item[1] for item in entries.values())

    def _forget(self, path):
        if (item := self._entries.pop(path, None)) is not None:
            self._total -= item[1]

    def _delete(self, path):
        try:
            self._safe_directory(path.parent)
            self._regular(path)
            path.unlink()
        except FileNotFoundError:
            pass
        except OSError:
            return False
        self._forget(path)
        self._leases.pop(path, None)
        self._accessed.pop(path, None)
        return True

    def _trim(self):
        if self._closed or self._entries is None:
            return
        now = time.monotonic()
        while self._leases and next(iter(self._leases.values())) <= now:
            self._leases.pop(next(iter(self._leases)))
        if self._total <= self.limit:
            return
        blocked_temporarily = False
        for path, _ in sorted(self._entries.items(), key=lambda row: row[1][2]):
            if self._total <= self.limit:
                return
            if self._active[path] or path in self._leases:
                blocked_temporarily = True
                continue
            self._delete(path)
        if self._total > self.limit and blocked_temporarily and self._timer is None:
            # Give Flutter time to start decoding a just-delivered path.
            self._timer = threading.Timer(3, self._deferred_trim)
            self._timer.daemon = True
            self._timer.start()

    def _deferred_trim(self):
        with self._lock:
            self._timer = None
            self._trim()

    @contextmanager
    def use(self, category, name):
        if not _LAYOUT[category][1].fullmatch(name):
            raise ValueError("无效的缓存文件名。")
        path = self.path(category, name)
        with self._lock:
            self._safe_directory(path.parent, create=True)
            try:
                self._regular(path)
            except FileNotFoundError:
                pass
            self._active[path] += 1
        try:
            yield path
        finally:
            with self._lock:
                self._active[path] -= 1
                if not self._active[path]:
                    del self._active[path]
                try:
                    self._safe_directory(path.parent)
                    info = self._regular(path)
                    # In-process access order, with file write time as the restart fallback.
                    # Never alter the image file to record a cache hit.
                    self._accessed[path] = time.time_ns()
                    self._leases.pop(path, None)
                    self._leases[path] = time.monotonic() + 2.5
                    if self._entries is None:
                        self._scan()
                    self._forget(path)
                    self._entries[path] = (category, info.st_size, self._accessed.get(path, info.st_mtime_ns))
                    self._total += info.st_size
                except OSError:
                    if self._entries is not None:
                        self._forget(path)
                self._trim()

    def snapshot(self):
        with self._lock:
            self._scan()
            kinds = {category: 0 for category in _LAYOUT}
            for category, size, _ in self._entries.values():
                kinds[category] += size
            return {"bytes": kinds, "limit": self.limit, "count": len(self._entries)}

    def configure(self, limit):
        if type(limit) is not int or not MIN_LIMIT <= limit <= MAX_LIMIT:
            raise ValueError("缓存上限须在 64 MiB 到 8 GiB 之间。")
        with self._lock:
            self._safe_directory(self._sidecar.parent, create=True)
            with NamedTemporaryFile(dir=self._sidecar.parent, delete=False) as output:
                staged = Path(output.name)
                try:
                    output.write(json.dumps({"limit": limit}).encode("utf-8"))
                    output.close()
                    staged.replace(self._sidecar)
                finally:
                    output.close()
                    staged.unlink(missing_ok=True)
            self.limit = limit
            self._scan()
            self._trim()
            return self.snapshot()

    def clear(self, category):
        if category not in (*_LAYOUT, "all"):
            raise ValueError("未知的预览缓存类型。")
        with self._lock:
            self._scan()
            skipped = 0
            for path, (kind, _, _) in list(self._entries.items()):
                if category not in (kind, "all"):
                    continue
                if self._active[path] or not self._delete(path):
                    skipped += 1
            return {**self.snapshot(), "skipped": skipped}

    def close(self):
        with self._lock:
            self._closed = True
            if self._timer is not None:
                self._timer.cancel()
