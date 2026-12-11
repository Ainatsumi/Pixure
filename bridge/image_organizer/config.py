"""应用配置与本地数据目录."""

from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

APP_NAME = "ImageOrganizer"
APP_TITLE = "Pixure"
VERSION = "0.1.0"

DEFAULT_CATEGORIES = ["风景", "人物", "截图", "表情包", "参考图"]


def default_home() -> Path:
    """本地数据目录：优先环境变量，其次 %LOCALAPPDATA%。"""
    env = os.environ.get("IMAGE_ORGANIZER_HOME")
    if env:
        return Path(env).expanduser()
    base = os.environ.get("LOCALAPPDATA")
    if not base:
        base = str(Path.home() / "AppData" / "Local")
    return Path(base) / APP_NAME


def _get(data: dict[str, Any], key: str, default: Any, types: tuple[type, ...]) -> Any:
    value = data.get(key, default)
    if value is None:
        return default
    if not isinstance(value, types):
        return default
    return value


def _int(value: Any, default: int, low: int = 0, high: int = 10**9) -> int:
    try:
        number = int(value)
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


@dataclass
class CleanupConfig:
    """定期清理规则."""

    enabled: bool = False
    interval_days: int = 7
    scopes: list[str] = field(default_factory=list)
    # 「待删」标记超过 N 天的图片 -> 移入回收站（0 表示关闭）
    purge_deleted_after_days: int = 3
    # 回收站中的图片超过 N 天后彻底删除
    trash_retention_days: int = 30
    # 收件箱目录：超过 N 天的图片自动归档到 organize_root（0 表示关闭）
    inbox_folder: str = ""
    inbox_archive_after_days: int = 0
    last_run: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "enabled": self.enabled,
            "interval_days": self.interval_days,
            "scopes": list(self.scopes),
            "purge_deleted_after_days": self.purge_deleted_after_days,
            "trash_retention_days": self.trash_retention_days,
            "inbox_folder": self.inbox_folder,
            "inbox_archive_after_days": self.inbox_archive_after_days,
            "last_run": self.last_run,
        }

    @classmethod
    def from_dict(cls, data: Any) -> "CleanupConfig":
        cfg = cls()
        if not isinstance(data, dict):
            return cfg
        cfg.enabled = bool(data.get("enabled", cfg.enabled))
        cfg.interval_days = _int(data.get("interval_days"), cfg.interval_days, 1, 365)
        scopes = data.get("scopes", [])
        if isinstance(scopes, list):
            cfg.scopes = [str(s) for s in scopes if isinstance(s, str) and s.strip()]
        cfg.purge_deleted_after_days = _int(
            data.get("purge_deleted_after_days"), cfg.purge_deleted_after_days, 0, 3650
        )
        cfg.trash_retention_days = _int(
            data.get("trash_retention_days"), cfg.trash_retention_days, 0, 3650
        )
        cfg.inbox_folder = str(data.get("inbox_folder") or "")
        cfg.inbox_archive_after_days = _int(
            data.get("inbox_archive_after_days"), cfg.inbox_archive_after_days, 0, 3650
        )
        cfg.last_run = str(data.get("last_run") or "")
        return cfg


@dataclass
class AppConfig:
    home: str = field(default_factory=lambda: str(default_home()))

    last_root: str = ""
    recent_roots: list[str] = field(default_factory=list)
    recursive: bool = True

    theme: str = "dark"
    thumb_size: int = 168
    local_layout: str = "grid"
    pixiv_layout: str = "masonry"
    show_preview: bool = True
    preview_width: int = 340
    sidebar_width: int = 236
    window_geometry: str = ""

    sort_key: str = "name"
    sort_desc: bool = False

    categories: list[str] = field(default_factory=lambda: list(DEFAULT_CATEGORIES))
    organize_root: str = ""
    copy_on_archive: bool = False
    confirm_delete: bool = True
    confirm_ops: bool = True

    cleanup: CleanupConfig = field(default_factory=CleanupConfig)

    # ---------- 路径 ----------
    @property
    def home_dir(self) -> Path:
        path = Path(self.home)
        path.mkdir(parents=True, exist_ok=True)
        return path

    @property
    def config_file(self) -> Path:
        return self.home_dir / "config.json"

    @property
    def state_file(self) -> Path:
        return self.home_dir / "state.json"

    @property
    def journal_file(self) -> Path:
        return self.home_dir / "journal.jsonl"

    @property
    def thumbs_dir(self) -> Path:
        path = self.home_dir / "thumbs"
        path.mkdir(parents=True, exist_ok=True)
        return path

    @property
    def trash_dir(self) -> Path:
        path = self.home_dir / "trash"
        path.mkdir(parents=True, exist_ok=True)
        return path

    # ---------- 读写 ----------
    @classmethod
    def load(cls, home: str | Path | None = None) -> "AppConfig":
        cfg = cls()
        if home is not None:
            cfg.home = str(home)
        path = cfg.config_file
        data: dict[str, Any] = {}
        try:
            if path.is_file():
                with open(path, "r", encoding="utf-8") as fp:
                    loaded = json.load(fp)
                if isinstance(loaded, dict):
                    data = loaded
        except (OSError, ValueError):
            data = {}

        if data:
            cfg.last_root = str(data.get("last_root") or "")
            recent = data.get("recent_roots")
            if isinstance(recent, list):
                cfg.recent_roots = [str(p) for p in recent if isinstance(p, str)][:12]
            cfg.recursive = bool(data.get("recursive", cfg.recursive))
            theme = data.get("theme")
            cfg.theme = theme if theme in ("dark", "light") else cfg.theme
            cfg.thumb_size = _int(data.get("thumb_size"), cfg.thumb_size, 96, 360)
            if data.get("local_layout") in ("grid", "masonry"):
                cfg.local_layout = data["local_layout"]
            if data.get("pixiv_layout") in ("grid", "masonry"):
                cfg.pixiv_layout = data["pixiv_layout"]
            cfg.show_preview = bool(data.get("show_preview", cfg.show_preview))
            cfg.preview_width = _int(data.get("preview_width"), cfg.preview_width, 240, 720)
            cfg.sidebar_width = _int(data.get("sidebar_width"), cfg.sidebar_width, 180, 480)
            cfg.window_geometry = str(data.get("window_geometry") or "")
            sort_key = data.get("sort_key")
            cfg.sort_key = sort_key if isinstance(sort_key, str) else cfg.sort_key
            cfg.sort_desc = bool(data.get("sort_desc", cfg.sort_desc))
            categories = data.get("categories")
            if isinstance(categories, list):
                cleaned: list[str] = []
                for name in categories:
                    if not isinstance(name, str):
                        continue
                    name = name.strip()
                    if name and name not in cleaned:
                        cleaned.append(name)
                if cleaned:
                    cfg.categories = cleaned
            cfg.organize_root = str(data.get("organize_root") or "")
            cfg.copy_on_archive = bool(data.get("copy_on_archive", cfg.copy_on_archive))
            cfg.confirm_delete = bool(data.get("confirm_delete", cfg.confirm_delete))
            cfg.confirm_ops = bool(data.get("confirm_ops", cfg.confirm_ops))
            cfg.cleanup = CleanupConfig.from_dict(data.get("cleanup"))
        return cfg

    def to_dict(self) -> dict[str, Any]:
        return {
            "version": VERSION,
            "last_root": self.last_root,
            "recent_roots": list(self.recent_roots),
            "recursive": self.recursive,
            "theme": self.theme,
            "thumb_size": self.thumb_size,
            "local_layout": self.local_layout,
            "pixiv_layout": self.pixiv_layout,
            "show_preview": self.show_preview,
            "preview_width": self.preview_width,
            "sidebar_width": self.sidebar_width,
            "window_geometry": self.window_geometry,
            "sort_key": self.sort_key,
            "sort_desc": self.sort_desc,
            "categories": list(self.categories),
            "organize_root": self.organize_root,
            "copy_on_archive": self.copy_on_archive,
            "confirm_delete": self.confirm_delete,
            "confirm_ops": self.confirm_ops,
            "cleanup": self.cleanup.to_dict(),
        }

    def save(self) -> None:
        path = self.config_file
        tmp = path.with_suffix(".json.tmp")
        try:
            with open(tmp, "w", encoding="utf-8") as fp:
                json.dump(self.to_dict(), fp, ensure_ascii=False, indent=2)
            os.replace(tmp, path)
        except OSError:
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass

    def remember_root(self, root: str | Path) -> None:
        """记录最近打开的目录。"""
        text = str(Path(root))
        self.last_root = text
        recent = [p for p in self.recent_roots if os.path.normcase(p) != os.path.normcase(text)]
        recent.insert(0, text)
        self.recent_roots = recent[:12]

    def add_category(self, name: str) -> bool:
        name = name.strip()
        if not name or name in self.categories:
            return False
        self.categories.append(name)
        return True

    def remove_category(self, name: str) -> bool:
        if name not in self.categories:
            return False
        self.categories.remove(name)
        return True


def pythonw_executable() -> str:
    """返回无控制台窗口的解释器路径（用于计划任务）。"""
    exe = Path(sys.executable)
    if sys.platform == "win32":
        candidate = exe.with_name("pythonw.exe")
        if candidate.is_file():
            return str(candidate)
    return str(exe)
