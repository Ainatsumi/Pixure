"""目录扫描、图片元数据、筛选与排序."""

from __future__ import annotations

import os
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Callable, Iterable

from PIL import Image, ImageFile

from .models import FLAG_DELETE, FLAG_KEEP, FLAG_MAYBE, ImageItem
from .state import StateStore

ImageFile.LOAD_TRUNCATED_IMAGES = True

IMAGE_EXTS: frozenset[str] = frozenset(
    {
        ".jpg",
        ".jpeg",
        ".jfif",
        ".png",
        ".gif",
        ".bmp",
        ".webp",
        ".tif",
        ".tiff",
        ".ico",
        ".avif",
        ".heic",
        ".heif",
    }
)

_DIGITS = re.compile(r"(\d+)")


def natural_key(text: str) -> tuple:
    """自然排序：img2 排在 img10 前面。"""
    parts = _DIGITS.split(text.lower())
    key: list[object] = []
    for index, part in enumerate(parts):
        if index % 2:
            key.append(int(part))
        else:
            key.append(part)
    return tuple(key)


def is_image_file(path: Path) -> bool:
    return path.suffix.lower() in IMAGE_EXTS


def _parse_exif_datetime(value: object) -> float | None:
    if not isinstance(value, str):
        return None
    text = value.strip().replace("\x00", "")
    for fmt in ("%Y:%m:%d %H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y:%m:%d %H:%M"):
        try:
            return datetime.strptime(text[:19], fmt).timestamp()
        except ValueError:
            continue
    return None


def probe_image(path: Path) -> tuple[int | None, int | None, float | None]:
    """读取尺寸与拍摄时间（只读文件头，不加载整张图）。"""
    width: int | None = None
    height: int | None = None
    taken: float | None = None
    try:
        with Image.open(path) as image:
            width, height = image.size
            if width <= 0 or height <= 0:
                width = height = None
            else:
                try:
                    exif = image.getexif()
                except Exception:
                    exif = None
                if exif:
                    taken = _parse_exif_datetime(exif.get(36867))  # DateTimeOriginal
                    if taken is None:
                        taken = _parse_exif_datetime(exif.get(306))  # DateTime
                    if taken is None:
                        try:
                            sub = exif.get_ifd(0x8769)
                            taken = _parse_exif_datetime(sub.get(36867))
                        except Exception:
                            taken = None
    except Exception:
        width = height = taken = None
    if taken is not None and taken > time.time() + 86400:
        taken = None
    return width, height, taken


def _iter_files(root: Path, recursive: bool, exclude: set[str]) -> Iterable[Path]:
    stack = [root]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as entries:
                for entry in entries:
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            if recursive and os.path.normcase(entry.path) not in exclude:
                                name = entry.name
                                if name.startswith(".") or name in ("$RECYCLE.BIN", "System Volume Information"):
                                    continue
                                stack.append(Path(entry.path))
                        elif entry.is_file(follow_symlinks=False):
                            name = entry.name
                            if name.startswith("."):
                                continue
                            suffix = Path(name).suffix.lower()
                            if suffix in IMAGE_EXTS:
                                yield Path(entry.path)
                    except OSError:
                        continue
        except (OSError, PermissionError):
            continue


ProgressFn = Callable[[int, int, str], None]
CancelFn = Callable[[], bool]


def scan_folder(
    root: str | Path,
    recursive: bool = True,
    on_progress: ProgressFn | None = None,
    cancel: threading.Event | None = None,
    state: StateStore | None = None,
    exclude_dirs: Iterable[str | Path] = (),
    workers: int = 8,
) -> list[ImageItem]:
    """扫描目录，返回图片条目（已合并标记/分类/哈希缓存）。"""
    root = Path(root)
    excluded = {os.path.normcase(str(p)) for p in exclude_dirs}
    if on_progress:
        on_progress(0, 0, "正在查找图片…")

    paths: list[Path] = []
    for path in _iter_files(root, recursive, excluded):
        paths.append(path)
        if cancel is not None and cancel.is_set():
            return []
        if on_progress and len(paths) % 200 == 0:
            on_progress(0, 0, f"正在查找图片… 已发现 {len(paths)} 张")

    total = len(paths)
    items: list[ImageItem] = []
    if total == 0:
        if on_progress:
            on_progress(0, 0, "没有找到图片")
        return items

    done = 0
    if on_progress:
        on_progress(0, total, f"正在读取元数据… 0/{total}")

    def build(path: Path) -> ImageItem:
        try:
            stat = path.stat()
            size = stat.st_size
            mtime = stat.st_mtime
        except OSError:
            size = 0
            mtime = 0.0
        width, height, taken = probe_image(path)
        return ImageItem(
            path=path,
            size=size,
            mtime=mtime,
            width=width,
            height=height,
            taken_at=taken,
        )

    worker_count = max(2, min(workers, (os.cpu_count() or 4) * 2))
    with ThreadPoolExecutor(max_workers=worker_count, thread_name_prefix="scan") as pool:
        futures = {pool.submit(build, path): path for path in paths}
        for future in as_completed(futures):
            if cancel is not None and cancel.is_set():
                for pending in futures:
                    pending.cancel()
                return []
            try:
                item = future.result()
            except Exception:
                continue
            if state is not None:
                state.apply(item)
            items.append(item)
            done += 1
            if on_progress and (done % 25 == 0 or done == total):
                on_progress(done, total, f"正在读取元数据… {done}/{total}")

    items.sort(key=lambda it: natural_key(it.name))
    if on_progress:
        on_progress(total, total, f"完成，共 {total} 张")
    return items


# ----------------------------------------------------------------------
# 筛选 / 排序
# ----------------------------------------------------------------------
SIZE_PRESETS: dict[str, str] = {
    "all": "任意大小",
    "lt_200k": "小于 200 KB",
    "200k_1m": "200 KB - 1 MB",
    "1m_5m": "1 MB - 5 MB",
    "gt_5m": "大于 5 MB",
}

RES_PRESETS: dict[str, str] = {
    "all": "任意分辨率",
    "lt_1mp": "低于 1 MP",
    "1_4mp": "1 - 4 MP",
    "4_8mp": "4 - 8 MP",
    "gt_8mp": "高于 8 MP",
}

DATE_PRESETS: dict[str, str] = {
    "all": "全部时间",
    "today": "今天",
    "week": "最近 7 天",
    "month": "最近 30 天",
    "year": "最近一年",
    "older": "一年以前",
}

FLAG_FILTERS: dict[str, str] = {
    "all": "全部",
    FLAG_KEEP: "保留",
    FLAG_MAYBE: "待定",
    FLAG_DELETE: "待删",
    "none": "未标记",
}

SORT_OPTIONS: dict[str, str] = {
    "name": "文件名",
    "date": "时间",
    "size": "文件大小",
    "pixels": "分辨率",
    "format": "格式",
    "flag": "标记",
}

UNCATEGORIZED = "__none__"


@dataclass
class Filters:
    query: str = ""
    flag: str = "all"
    category: str | None = None
    formats: set[str] = field(default_factory=set)
    size: str = "all"
    resolution: str = "all"
    date: str = "all"

    def is_active(self) -> bool:
        return bool(
            self.query.strip()
            or self.flag != "all"
            or self.category
            or self.formats
            or self.size != "all"
            or self.resolution != "all"
            or self.date != "all"
        )

    def reset(self) -> None:
        self.query = ""
        self.flag = "all"
        self.category = None
        self.formats.clear()
        self.size = "all"
        self.resolution = "all"
        self.date = "all"


def _size_range(preset: str) -> tuple[int, int]:
    return {
        "lt_200k": (0, 200 * 1024),
        "200k_1m": (200 * 1024, 1024 * 1024),
        "1m_5m": (1024 * 1024, 5 * 1024 * 1024),
        "gt_5m": (5 * 1024 * 1024, 1 << 62),
    }.get(preset, (0, 1 << 62))


def _res_range(preset: str) -> tuple[int, int]:
    return {
        "lt_1mp": (0, 1_000_000),
        "1_4mp": (1_000_000, 4_000_000),
        "4_8mp": (4_000_000, 8_000_000),
        "gt_8mp": (8_000_000, 1 << 62),
    }.get(preset, (0, 1 << 62))


def _date_range(preset: str) -> tuple[float, float]:
    now = time.time()
    if preset == "today":
        local = datetime.now()
        start = local.replace(hour=0, minute=0, second=0, microsecond=0)
        return start.timestamp(), now + 1
    if preset == "week":
        return now - 7 * 86400, now + 1
    if preset == "month":
        return now - 30 * 86400, now + 1
    if preset == "year":
        return now - 365 * 86400, now + 1
    if preset == "older":
        return 0, now - 365 * 86400
    return 0, 1 << 62


def filter_items(items: Iterable[ImageItem], filters: Filters) -> list[ImageItem]:
    query = filters.query.strip().lower()
    size_low, size_high = _size_range(filters.size)
    res_low, res_high = _res_range(filters.resolution)
    date_low, date_high = _date_range(filters.date)
    flag = filters.flag
    category = filters.category
    formats = filters.formats

    result: list[ImageItem] = []
    for item in items:
        if query and query not in item.name.lower():
            continue
        if flag != "all":
            if flag == "none":
                if item.flag:
                    continue
            elif item.flag != flag:
                continue
        if category:
            if category == UNCATEGORIZED:
                if item.category:
                    continue
            elif item.category != category:
                continue
        if formats and item.ext not in formats:
            continue
        if filters.size != "all" and not (size_low <= item.size < size_high):
            continue
        if filters.resolution != "all" and not (res_low <= item.pixels < res_high):
            continue
        if filters.date != "all":
            stamp = item.date
            if not (date_low <= stamp < date_high):
                continue
        result.append(item)
    return result


def sort_items(items: list[ImageItem], sort_key: str = "name", desc: bool = False) -> list[ImageItem]:
    if sort_key == "date":
        key = lambda it: (it.date, natural_key(it.name))
    elif sort_key == "size":
        key = lambda it: (it.size, natural_key(it.name))
    elif sort_key == "pixels":
        key = lambda it: (it.pixels, natural_key(it.name))
    elif sort_key == "format":
        key = lambda it: (it.ext, natural_key(it.name))
    elif sort_key == "flag":
        order = {FLAG_KEEP: 0, FLAG_MAYBE: 1, FLAG_DELETE: 2, None: 3}
        key = lambda it: (order.get(it.flag, 3), natural_key(it.name))
    else:
        key = lambda it: natural_key(it.name)
    return sorted(items, key=key, reverse=desc)


def apply_view(items: list[ImageItem], filters: Filters, sort_key: str, desc: bool) -> list[ImageItem]:
    return sort_items(filter_items(items, filters), sort_key, desc)


def count_by_flag(items: Iterable[ImageItem]) -> dict[str, int]:
    counts = {"all": 0, FLAG_KEEP: 0, FLAG_MAYBE: 0, FLAG_DELETE: 0, "none": 0}
    for item in items:
        counts["all"] += 1
        if item.flag in (FLAG_KEEP, FLAG_MAYBE, FLAG_DELETE):
            counts[item.flag] += 1
        else:
            counts["none"] += 1
    return counts


def count_by_category(items: Iterable[ImageItem]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for item in items:
        name = item.category or UNCATEGORIZED
        counts[name] = counts.get(name, 0) + 1
    return counts


def count_by_format(items: Iterable[ImageItem]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for item in items:
        counts[item.ext] = counts.get(item.ext, 0) + 1
    return counts


def total_size(items: Iterable[ImageItem]) -> int:
    return sum(item.size for item in items)
