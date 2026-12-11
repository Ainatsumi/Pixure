"""本地状态库：标记、分类、哈希缓存。

- 标记/分类写入 state.json（体积小，立即保存，重启不丢）
- 哈希缓存写入 hashes.json（体积大，批量写入，可随时重建）
"""

from __future__ import annotations

import json
import os
import threading
import time
from pathlib import Path
from typing import Any

from .models import ImageItem


def _norm(path: str | Path) -> str:
    return os.path.normcase(str(path))


class StateStore:
    def __init__(self, path: Path, hashes_path: Path | None = None) -> None:
        self.path = Path(path)
        self.hashes_path = Path(hashes_path) if hashes_path else self.path.with_name("hashes.json")
        self._lock = threading.RLock()
        # path -> {"flag": str, "ts": float, "path": str}
        self.flags: dict[str, dict[str, Any]] = {}
        # path -> {"category": str, "ts": float, "path": str}
        self.categories: dict[str, dict[str, Any]] = {}
        # path -> {"size": int, "mtime": float, "sha": str, "dhash": int}
        self.hashes: dict[str, dict[str, Any]] = {}
        self._dirty_state = False
        self._dirty_hashes = False
        self._last_hash_save = 0.0
        self._suspend_hashes = 0
        self.load()

    # ------------------------------------------------------------------
    def load(self) -> None:
        state = self._read_json(self.path)
        flags = state.get("flags")
        if isinstance(flags, dict):
            for key, value in flags.items():
                if isinstance(value, dict) and value.get("flag"):
                    self.flags[str(key)] = value
                elif isinstance(value, str):
                    self.flags[str(key)] = {"flag": value, "ts": 0.0}
        categories = state.get("categories")
        if isinstance(categories, dict):
            for key, value in categories.items():
                if isinstance(value, dict) and value.get("category"):
                    self.categories[str(key)] = value
                elif isinstance(value, str):
                    self.categories[str(key)] = {"category": value, "ts": 0.0}

        hashes = self._read_json(self.hashes_path).get("hashes")
        if isinstance(hashes, dict):
            for key, value in hashes.items():
                if isinstance(value, dict):
                    self.hashes[str(key)] = value

    @staticmethod
    def _read_json(path: Path) -> dict:
        try:
            if not path.is_file():
                return {}
            with open(path, "r", encoding="utf-8") as fp:
                data = json.load(fp)
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError):
            return {}

    @staticmethod
    def _write_json(path: Path, payload: dict) -> bool:
        tmp = path.with_suffix(path.suffix + ".tmp")
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            with open(tmp, "w", encoding="utf-8") as fp:
                json.dump(payload, fp, ensure_ascii=False)
            os.replace(tmp, path)
            return True
        except OSError:
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass
            return False

    def save(self, force: bool = True) -> None:
        """保存标记/分类。"""
        with self._lock:
            if not self._dirty_state:
                return
            payload = {
                "version": 1,
                "flags": self.flags,
                "categories": self.categories,
            }
            self._dirty_state = False
        if not self._write_json(self.path, payload):
            with self._lock:
                self._dirty_state = True

    def save_hashes(self, force: bool = False) -> None:
        with self._lock:
            if self._suspend_hashes:
                return
            if not self._dirty_hashes:
                return
            now = time.time()
            if not force and now - self._last_hash_save < 5.0:
                return
            payload = {"version": 1, "hashes": self.hashes}
            self._dirty_hashes = False
            self._last_hash_save = now
        if not self._write_json(self.hashes_path, payload):
            with self._lock:
                self._dirty_hashes = True

    # ---------- 标记 ----------
    def get_flag(self, path: str | Path) -> str | None:
        with self._lock:
            record = self.flags.get(_norm(path))
        return record.get("flag") if record else None

    def set_flag(self, path: str | Path, flag: str | None) -> None:
        key = _norm(path)
        with self._lock:
            if flag:
                self.flags[key] = {"flag": flag, "ts": time.time(), "path": str(path)}
            else:
                self.flags.pop(key, None)
            self._dirty_state = True
        self.save()

    def flag_age_days(self, path: str | Path) -> float:
        with self._lock:
            record = self.flags.get(_norm(path))
        if not record:
            return 0.0
        ts = float(record.get("ts") or 0)
        if ts <= 0:
            return 0.0
        return (time.time() - ts) / 86400.0

    def flagged_paths(self, flag: str) -> list[str]:
        with self._lock:
            return [key for key, value in self.flags.items() if value.get("flag") == flag]

    def flagged_entries(self, flag: str) -> list[dict[str, Any]]:
        with self._lock:
            return [
                dict(value, key=key)
                for key, value in self.flags.items()
                if value.get("flag") == flag
            ]

    # ---------- 分类 ----------
    def get_category(self, path: str | Path) -> str | None:
        with self._lock:
            record = self.categories.get(_norm(path))
        return record.get("category") if record else None

    def set_category(self, path: str | Path, category: str | None) -> None:
        key = _norm(path)
        with self._lock:
            if category:
                self.categories[key] = {
                    "category": category,
                    "ts": time.time(),
                    "path": str(path),
                }
            else:
                self.categories.pop(key, None)
            self._dirty_state = True
        self.save()

    # ---------- 哈希缓存 ----------
    def get_hash(self, path: str | Path, size: int, mtime: float) -> dict[str, Any] | None:
        with self._lock:
            record = self.hashes.get(_norm(path))
        if not record:
            return None
        if int(record.get("size", -1)) != int(size):
            return None
        if abs(float(record.get("mtime", 0)) - float(mtime)) > 0.001:
            return None
        return record

    def put_hash(
        self,
        path: str | Path,
        size: int,
        mtime: float,
        sha: str | None,
        dhash: int | None,
    ) -> None:
        with self._lock:
            self.hashes[_norm(path)] = {
                "size": int(size),
                "mtime": float(mtime),
                "sha": sha,
                "dhash": dhash,
            }
            self._dirty_hashes = True
        self.save_hashes()

    def bulk_put_hashes(
        self,
        records: list[tuple[Path, int, float, str | None, int | None]],
    ) -> None:
        """批量写入哈希缓存，只落盘一次。"""
        if not records:
            return
        with self._lock:
            for path, size, mtime, sha, dhash in records:
                key = _norm(path)
                existing = self.hashes.get(key) or {}
                same_file = (
                    int(existing.get("size", -1)) == int(size)
                    and abs(float(existing.get("mtime", 0)) - float(mtime)) <= 0.001
                )
                self.hashes[key] = {
                    "size": int(size),
                    "mtime": float(mtime),
                    "sha": sha if sha is not None else (existing.get("sha") if same_file else None),
                    "dhash": dhash
                    if dhash is not None
                    else (existing.get("dhash") if same_file else None),
                }
            self._dirty_hashes = True
        self.save_hashes(force=True)

    # ---------- 应用到条目 ----------
    def apply(self, item: ImageItem) -> ImageItem:
        item.flag = self.get_flag(item.path)
        item.category = self.get_category(item.path)
        cached = self.get_hash(item.path, item.size, item.mtime)
        if cached:
            sha = cached.get("sha")
            dhash = cached.get("dhash")
            item.sha = sha if isinstance(sha, str) else None
            item.dhash = int(dhash) if isinstance(dhash, int) else None
        return item

    def forget(self, path: str | Path) -> None:
        key = _norm(path)
        with self._lock:
            self.flags.pop(key, None)
            self.categories.pop(key, None)
            self.hashes.pop(key, None)
            self._dirty_state = True
            self._dirty_hashes = True
        self.save()
        self.save_hashes(force=True)
