"""JSON Lines bridge from the Flutter UI to the existing Pixure Python core."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import re
import sys
import tempfile
import threading
import traceback

from PIL import Image, ImageOps

# Source checkout and installed app both keep the core beside this script.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from image_organizer.config import default_home
from image_organizer.core.library import scan_folder
from image_organizer.core.pixiv import PixivLoginRequired, _ID, artwork_id
from image_organizer.core.pixiv_gallery import (
    RANKING_MODES, PixivGallery, PixivItem, PixivRankingRestricted, PixivSearchFilters, _image_url,
)


class InvalidArtworkReference(ValueError):
    pass


def serialize(item: PixivItem) -> dict:
    return {
        "id": item.work_id,
        "title": item.title,
        "author": item.author,
        "authorId": item.author_id,
        "tags": item.tags,
        "restricted": item.restricted,
        "width": item.width or 0,
        "height": item.height or 0,
        "pageCount": item.page_count,
        "bookmarked": item.bookmarked,
        "cover": {"url": item.image_url, "fallback": item.fallback_url},
        "thumbnail": item.thumbnail_url,
        "original": item.original_url,
    }


class Bridge:
    def __init__(self) -> None:
        self.home = default_home()
        self.gallery = PixivGallery(self.home)
        self.local_cache = self.home / "thumbs" / "flutter-local"
        self.closed = threading.Event()
        self.output_lock = threading.Lock()

    def send(self, message: dict) -> None:
        if self.closed.is_set():
            return
        with self.output_lock:
            try:
                print(json.dumps(message, ensure_ascii=False), flush=True)
            except OSError:
                self.closed.set()

    def execute(self, request: dict) -> None:
        request_id = request["id"]
        try:
            result = self.dispatch(request)
        except FileExistsError as error:
            self.send({"id": request_id, "error": str(error), "code": "exists"})
        except PixivLoginRequired as error:
            self.send({"id": request_id, "error": str(error), "code": "login_required"})
        except PixivRankingRestricted as error:
            self.send({"id": request_id, "error": str(error), "code": "ranking_restricted"})
        except InvalidArtworkReference as error:
            self.send({"id": request_id, "error": str(error), "code": "invalid_artwork"})
        except (OSError, ValueError, RuntimeError, EOFError) as error:
            self.send({"id": request_id, "error": str(error)})
        except Exception:
            traceback.print_exc(file=sys.stderr)
            self.send({"id": request_id, "error": "Pixure 桥接进程处理请求失败。"})
        else:
            self.send({"id": request_id, "result": result})

    def dispatch(self, request: dict):
        operation = request["op"]
        if operation == "hello":
            return {"version": 1, "downloadRoot": str(self.home / "pixiv")}
        if operation == "localScan":
            directory = Path(request["directory"])
            if not directory.is_absolute() or not directory.is_dir():
                raise ValueError("找不到所选图片文件夹。")
            return [
                {"path": str(item.path), "title": item.name, "width": item.width or 0,
                 "height": item.height or 0, "revision": f"{item.mtime}:{item.size}"}
                for item in scan_folder(directory, cancel=self.closed)
            ]
        if operation == "localPreview":
            return self.local_preview(Path(request["path"]), request["maxEdge"])
        if operation == "accountId":
            return self.gallery.account_id()
        if operation == "authStatus":
            return self.gallery.login_status()
        if operation == "login":
            return self.gallery.monitored_login(self.closed)
        if operation in ("profile", "setFollow"):
            author = request.get("author")
            if not isinstance(author, str) or not re.fullmatch(_ID, author):
                raise ValueError("无效的 Pixiv 作者 ID。")
            if operation == "profile":
                return self.gallery.profile_info(author)
            owner = request.get("owner")
            if (not isinstance(owner, str) or not re.fullmatch(_ID, owner)
                    or "visibility" not in request or request["visibility"] not in ("public", "private", None)):
                raise ValueError("无效的关注操作。")
            return self.gallery.set_follow(author, owner, request["visibility"])
        if operation == "similar":
            items, remaining = self.gallery.similar(request.get("work"), request.get("remaining"))
            return {"items": [serialize(item) for item in items], "remaining": remaining}
        if operation == "searchTags":
            try:
                return self.gallery.search_tags(request.get("word"))
            except (ValueError, KeyError, TypeError, OSError) as error:
                raise OSError("无法获取 Pixiv 标签，稍后可重试。") from error
        if operation == "works":
            query = request.get("query", "")
            page = request.get("page", 1)
            if not isinstance(query, str) or len(query) > 300 or type(page) is not int or page < 1:
                raise ValueError("无效的关键词或页码。")
            query = query.strip()
            kind = request.get("kind", "search" if query else "daily")
            if not isinstance(kind, str) or kind not in RANKING_MODES | {"search", "author", "tag"}:
                raise ValueError("未知的 Pixiv 列表类型。")
            if kind == "author" and not re.fullmatch(_ID, query):
                raise ValueError("无效的 Pixiv 作者 ID。")
            if kind in ("search", "tag") and not query:
                raise ValueError("请输入关键词或标签。")
            filters = PixivSearchFilters.from_wire(request.get("filters")) if kind == "search" else None
            items, more = self.gallery.works(query, page, kind, filters=filters)
            return {"items": [serialize(item) for item in items], "more": more}
        if operation == "personal":
            kind, visibility = request.get("kind"), request.get("visibility")
            page, expected_owner = request.get("page", 1), request.get("expectedOwner")
            if (kind not in ("bookmarks", "following", "followUpdates", "recommendations") or visibility not in ("public", "private")
                    or type(page) is not int or page < 1
                    or (expected_owner is not None and (
                        not isinstance(expected_owner, str) or not re.fullmatch(_ID, expected_owner)))):
                raise ValueError("无效的 Pixiv 账号列表请求。")
            owner, actual_page, items, more = self.gallery.personal(kind, visibility, page, expected_owner)
            if kind == "following":
                rows = [{"id": item.id, "name": item.name, "avatar": item.avatar} for item in items]
            else:
                rows = [serialize(item) for item in items]
            return {"owner": owner, "page": actual_page, "items": rows, "more": more}
        if operation in ("bookmark", "setBookmark"):
            work = request.get("work")
            if not isinstance(work, str) or not re.fullmatch(_ID, work):
                raise ValueError("无效的 Pixiv 作品 ID。")
            if operation == "bookmark":
                return self.gallery.bookmark(work)
            owner, bookmark = request.get("owner"), request.get("bookmark")
            visibility = request.get("visibility")
            if (not isinstance(owner, str) or not re.fullmatch(_ID, owner)
                    or visibility not in (None, "public", "private")
                    or (visibility is None and (
                        not isinstance(bookmark, str) or not re.fullmatch(_ID, bookmark)))
                    or (visibility is not None and bookmark is not None)):
                raise ValueError("无效的 Pixiv 收藏操作。")
            return self.gallery.set_bookmark(work, owner, bookmark, visibility)
        if operation == "artwork":
            reference = request.get("reference")
            try:
                if not isinstance(reference, str) or len(reference) > 2048:
                    raise ValueError()
                work = artwork_id(reference)
            except ValueError as error:
                raise InvalidArtworkReference("请输入 Pixiv 作品链接或作品 ID。") from error
            return serialize(self.gallery.artwork(work))
        if operation in ("pages", "detail"):
            item = PixivItem(
                path=self.gallery.cache,
                work_id=artwork_id(request["work"]),
                title=request.get("title", ""),
                author=request.get("author", ""),
            )
            pages = [serialize(page) for page in self.gallery.pages(item)]
            if operation == "detail":
                return {"work": serialize(self.gallery.artwork(item.work_id)), "pages": pages}
            return pages
        if operation == "image":
            url = _image_url(request.get("url"))
            if not url:
                raise ValueError("无效的 Pixiv 预览图片。")
            item = PixivItem(
                path=self.gallery._cache_path(url),
                image_url=url,
                fallback_url=_image_url(request.get("fallback")),
            )
            return str(self.gallery.image_path(item, refresh=request.get("refresh") is True))
        if operation == "download":
            destination = Path(request.get("directory") or self.home / "pixiv").expanduser()
            if not destination.is_absolute():
                raise ValueError("请选择原图的绝对保存路径。")
            work = artwork_id(request["work"])
            page_index = request.get("pageIndex")
            if page_index is not None and (type(page_index) is not int or page_index < 0):
                raise ValueError("无效的 Pixiv 作品页码。")

            def progress(done, total, message):
                self.send({"id": request["id"], "progress": message, "done": done, "total": total,
                           "folder": str(destination / work)})

            path = self.gallery.download(
                work, destination, progress, self.closed, page_index=page_index,
                save_copy=request.get("saveCopy") is True,
            )
            return str(path)
        raise ValueError("未知的 Pixiv 桥接请求。")

    def local_preview(self, path: Path, max_edge: int) -> str:
        if not path.is_absolute() or max_edge not in (480, 1200, 2400):
            raise ValueError("无效的本地预览请求。")
        stat = path.stat()
        identity = f"{path}|{stat.st_mtime_ns}|{stat.st_size}|{max_edge}"
        cached = self.local_cache / f"{sha256(identity.encode('utf-8')).hexdigest()}.png"
        if cached.is_file():
            return str(cached)
        self.local_cache.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=self.local_cache, delete=False) as output:
            staged = Path(output.name)
            try:
                with Image.open(path) as original:
                    original.draft("RGB", (max_edge, max_edge))
                    image = ImageOps.exif_transpose(original)
                    image.thumbnail((max_edge, max_edge), Image.Resampling.LANCZOS)
                    if image.mode not in ("RGB", "RGBA"):
                        image = image.convert("RGBA")
                    image.save(output, "PNG")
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


def main() -> None:
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")
    bridge = Bridge()
    with (
        ThreadPoolExecutor(max_workers=1) as session,
        ThreadPoolExecutor(max_workers=1) as downloads,
        ThreadPoolExecutor(max_workers=4) as images,
        ThreadPoolExecutor(max_workers=1) as local,
    ):
        try:
            for line in sys.stdin:
                try:
                    request = json.loads(line)
                    if not isinstance(request, dict) or type(request.get("id")) is not int:
                        continue
                    operation = request["op"]
                except (ValueError, KeyError):
                    continue
                if operation == "hello":
                    bridge.execute(request)
                else:
                    worker = {
                        "image": images, "localPreview": images, "localScan": local,
                        "download": downloads, "searchTags": images,
                    }.get(operation, session)
                    worker.submit(bridge.execute, request)
        finally:
            bridge.closed.set()
            session.shutdown(wait=False, cancel_futures=True)
            downloads.shutdown(wait=False, cancel_futures=True)
            images.shutdown(wait=False, cancel_futures=True)
            local.shutdown(wait=False, cancel_futures=True)


if __name__ == "__main__":
    main()
