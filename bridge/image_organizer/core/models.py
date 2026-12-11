"""核心数据模型."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

FLAG_KEEP = "keep"
FLAG_MAYBE = "maybe"
FLAG_DELETE = "delete"

FLAG_LABELS: dict[str, str] = {
    FLAG_KEEP: "保留",
    FLAG_MAYBE: "待定",
    FLAG_DELETE: "待删",
}
FLAG_COLORS: dict[str, str] = {
    FLAG_KEEP: "#3fbf7f",
    FLAG_MAYBE: "#e3a53d",
    FLAG_DELETE: "#e2645c",
}
FLAG_SHORT: dict[str, str] = {
    FLAG_KEEP: "留",
    FLAG_MAYBE: "定",
    FLAG_DELETE: "删",
}


def human_size(num: int | float | None) -> str:
    if not num or num < 0:
        return "-"
    value = float(num)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024 or unit == "TB":
            if unit == "B":
                return f"{int(value)} B"
            return f"{value:.1f} {unit}"
        value /= 1024
    return f"{value:.1f} TB"


def format_timestamp(ts: float | None, with_time: bool = True) -> str:
    if not ts or ts <= 0:
        return "-"
    try:
        dt = datetime.fromtimestamp(ts)
    except (OSError, OverflowError, ValueError):
        return "-"
    return dt.strftime("%Y-%m-%d %H:%M" if with_time else "%Y-%m-%d")


@dataclass
class ImageItem:
    """一张图片的索引记录。"""

    path: Path
    size: int = 0
    mtime: float = 0.0
    width: int | None = None
    height: int | None = None
    taken_at: float | None = None
    flag: str | None = None
    category: str | None = None
    sha: str | None = None
    dhash: int | None = None

    # ---------- 派生属性 ----------
    @property
    def name(self) -> str:
        return self.path.name

    @property
    def folder(self) -> Path:
        return self.path.parent

    @property
    def ext(self) -> str:
        return self.path.suffix.lower()

    @property
    def pixels(self) -> int:
        if self.width and self.height:
            return self.width * self.height
        return 0

    @property
    def resolution(self) -> str:
        if self.width and self.height:
            return f"{self.width}×{self.height}"
        return "-"

    @property
    def megapixels(self) -> float:
        return self.pixels / 1_000_000 if self.pixels else 0.0

    @property
    def date(self) -> float:
        """用于排序/筛选的代表时间：优先拍摄时间。"""
        return self.taken_at or self.mtime

    @property
    def flag_label(self) -> str:
        return FLAG_LABELS.get(self.flag or "", "")

    def key(self) -> str:
        """大小写不敏感的唯一键（Windows 路径）。"""
        import os

        return os.path.normcase(str(self.path))

    def age_days(self) -> float:
        import time

        return (time.time() - self.mtime) / 86400.0
