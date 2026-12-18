"""Bounded, cancellable local gallery scanning and read-only previews."""

from hashlib import sha256
from contextlib import nullcontext
import os
from pathlib import Path
import stat
import tempfile

from PIL import Image, ImageOps

from .library import IMAGE_EXTS, natural_key


def check_cancel(cancel):
    if cancel.is_set():
        raise InterruptedError("扫描已取消。")


def _paths(root, cancel, excluded):
    pending = [root]
    while pending:
        check_cancel(cancel)
        current = pending.pop()
        try:
            with os.scandir(current) as entries:
                for entry in entries:
                    check_cancel(cancel)
                    if entry.name.startswith("."):
                        continue
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            if entry.name in ("$RECYCLE.BIN", "System Volume Information"):
                                continue
                            if getattr(entry.stat(follow_symlinks=False), "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                                continue
                            child = Path(entry.path)
                            if child not in excluded:
                                pending.append(child)
                        elif Path(entry.name).suffix.lower() in IMAGE_EXTS and entry.is_file(follow_symlinks=False):
                            yield Path(entry.path)
                    except OSError:
                        # A changing directory needn't discard the rest of the scan.
                        continue
        except InterruptedError:
            raise
        except OSError as error:
            if current == root:
                raise OSError("无法读取所选图片文件夹。") from error


def local_info(path):
    width = height = 0
    animated = False
    error = None
    revision = ""
    try:
        file = path.stat()
        revision = f"{file.st_mtime_ns}:{file.st_size}"
        with Image.open(path) as image:
            width, height = image.size
            try:
                orientation = image.getexif().get(274, 1)
            except (OSError, ValueError, TypeError):
                orientation = 1
            if orientation in (5, 6, 7, 8):
                width, height = height, width
            animated = image.format == "GIF" and getattr(image, "is_animated", False)
    except Image.DecompressionBombError:
        error = "图片尺寸过大，无法安全预览。"
    except (OSError, ValueError, SyntaxError):
        error = "图片已损坏、无法读取或格式不受支持。"
    return dict(
        path=str(path), title=path.name, revision=revision, width=width, height=height,
        staticPreview=animated, previewError=error,
    )


def scan_local_batches(root, cancel, emit, batch_size=32, *, excluded=()):
    if not root.is_absolute() or not root.is_dir():
        raise ValueError("找不到所选图片文件夹。")
    root = Path(os.path.abspath(root))
    if any(root.is_relative_to(folder) for folder in excluded):
        raise ValueError("请选择源图文件夹，而不是 Pixure 预览缓存文件夹。")
    batch = []
    total = 0
    for path in _paths(root, cancel, excluded):
        check_cancel(cancel)
        batch.append(local_info(path))
        if len(batch) >= batch_size:
            check_cancel(cancel)
            emit(sorted(batch, key=lambda row: natural_key(row["title"])))
            total += len(batch)
            batch = []
    check_cancel(cancel)
    if batch:
        emit(sorted(batch, key=lambda row: natural_key(row["title"])))
        total += len(batch)
    return total


def local_preview(path, max_edge, cache, *, manager=None, cancel=None):
    if not path.is_absolute() or (
        max_edge is not None and (type(max_edge) is not int or max_edge not in (480, 1200, 2400))
    ):
        raise ValueError("无效的本地预览请求。")
    try:
        source = path.stat()
        key = f"oriented-v2|{path}|{source.st_mtime_ns}|{source.st_size}|{max_edge}"
        name = f"{sha256(key.encode('utf-8')).hexdigest()}.png"
        guard = manager.use("local", name) if manager is not None else nullcontext(cache / name)
        with guard as cached:
            if cancel is not None and cancel.is_set():
                raise InterruptedError("本地预览已取消。")
            if cached.is_file():
                return str(cached)
            cache.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=cached.parent, delete=False) as output:
                staged = Path(output.name)
                try:
                    with Image.open(path) as original:
                        # Explicitly decode only frame 0; animated GIFs are identified in the scan.
                        if max_edge is not None:
                            original.draft("RGB", (max_edge, max_edge))
                        image = ImageOps.exif_transpose(original)
                        if max_edge is not None:
                            image.thumbnail((max_edge, max_edge), Image.Resampling.LANCZOS)
                        if image.mode not in ("RGB", "RGBA"):
                            image = image.convert("RGBA")
                        image.save(output, "PNG")
                    if cancel is not None and cancel.is_set():
                        raise InterruptedError("本地预览已取消。")
                    output.close()
                    try:
                        staged.replace(cached)
                    except PermissionError:
                        if not cached.is_file():
                            raise
                finally:
                    output.close()
                    staged.unlink(missing_ok=True)
            return str(cached)
    except InterruptedError:
        raise
    except Image.DecompressionBombError as error:
        raise ValueError("图片尺寸过大，无法安全预览。") from error
    except (OSError, ValueError, SyntaxError) as error:
        raise OSError("无法预览本地图片：文件可能已损坏、无法读取或格式不受支持。") from error


def duplicate_groups(first, second, cancel, *, excluded=()):
    """Read only. Compare equal-sized candidates and ignore overlapping paths."""
    sizes = {}
    seen = set()
    for root in dict.fromkeys((first, second)):
        if not root.is_absolute() or not root.is_dir():
            raise ValueError("找不到所选图片文件夹。")
        root = root.resolve()
        if any(root.is_relative_to(folder) for folder in excluded):
            raise ValueError("请选择源图文件夹。")
        for path in _paths(root, cancel, excluded):
            if path in seen:
                continue
            seen.add(path)
            try:
                info = path.stat(follow_symlinks=False)
                if not info.st_size or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                    continue
                sizes.setdefault(info.st_size, []).append(path)
            except OSError:
                continue
    result = []
    for paths in sizes.values():
        if len(paths) < 2:
            continue
        groups = {}
        for path in paths:
            check_cancel(cancel)
            digest = sha256()
            try:
                with path.open("rb") as stream:
                    while chunk := stream.read(262144):
                        check_cancel(cancel)
                        digest.update(chunk)
                groups.setdefault(digest.digest(), []).append(str(path))
            except InterruptedError:
                raise
            except OSError:
                continue
        result.extend(group for group in groups.values() if len(group) > 1)
    return result
