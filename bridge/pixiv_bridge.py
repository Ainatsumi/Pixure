"""JSON Lines bridge from the Flutter UI to the existing Pixure Python core."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import sys
import threading
import time
import traceback

# Source checkout and installed app both keep the core beside this script.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from image_organizer.config import default_home
from image_organizer.core.local_images import duplicate_groups, local_preview, scan_local_batches
from image_organizer.core.preview_cache import PreviewCache
from image_organizer.core.edge_session import edge_executable
from image_organizer.core.image_work import ImageWork
from image_organizer.core.network_routes import NetworkRoute, load_route, save_route, using_route
from image_organizer.core.network_diagnostics import diagnose
from image_organizer.core.update_checks import UpdateCheckError, Updates
from image_organizer.core import performance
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
        "animated": item.animated,
        "preloadEligible": item.preload_eligible,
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
        self.network, self.network_recovered = load_route(self.home)
        self.updates = Updates()
        self.preview_cache = PreviewCache(self.home)
        self.gallery = PixivGallery(self.home, self.preview_cache)
        self.local_cache = self.preview_cache.path("local", "")
        self.closed = threading.Event()
        self.output_lock = threading.Lock()
        self.active_lock = threading.Lock()
        self.active: dict[int, threading.Event] = {}
        self.image_work: ImageWork | None = None

    def register(self, request_id: int) -> threading.Event:
        cancel = threading.Event()
        with self.active_lock:
            self.active[request_id] = cancel
        return cancel

    def cancel(self, request_id: int) -> None:
        with self.active_lock:
            event = self.active.get(request_id)
            if event is not None:
                event.set()
        if self.image_work is not None:
            if (discarded := self.image_work.discard(request_id)) is not None:
                discarded()  # Fast cancelled response even if every worker is busy.

    def stop(self) -> None:
        self.closed.set()
        self.preview_cache.close()
        if self.image_work is not None:
            self.image_work.close()
        with self.active_lock:
            for event in self.active.values():
                event.set()

    def send(self, message: dict) -> None:
        if self.closed.is_set():
            return
        with self.output_lock:
            try:
                print(json.dumps(message, ensure_ascii=False), flush=True)
            except OSError:
                self.closed.set()

    def execute(self, request: dict, cancel: threading.Event | None = None) -> None:
        request_id = request["id"]
        token, trace, started = performance.begin(request.get("_queued_at"))
        message = {"id": request_id}
        try:
            if cancel is not None and cancel.is_set():
                raise InterruptedError("操作已取消。")
            with using_route(self.network):
                message["result"] = self.dispatch(request, cancel)
            if cancel is not None and cancel.is_set() and request["op"] not in ("download", "localScan"):
                message.pop("result", None)
                raise InterruptedError("操作已取消。")
        except InterruptedError as error:
            message.update(error=str(error), code="cancelled")
        except UpdateCheckError as error:
            message.update(error=str(error), code=error.code)
        except FileExistsError as error:
            message.update(error=str(error), code="exists")
        except PixivLoginRequired as error:
            message.update(error=str(error), code="login_required")
        except PixivRankingRestricted as error:
            message.update(error=str(error), code="ranking_restricted")
        except InvalidArtworkReference as error:
            message.update(error=str(error), code="invalid_artwork")
        except (OSError, ValueError, RuntimeError, EOFError) as error:
            message.update(error=str(error))
        except Exception:
            traceback.print_exc(file=sys.stderr)
            message.update(error="Pixure 桥接进程处理请求失败。")
        finally:
            if (timing := performance.finish(token, trace, started)) is not None:
                message["timing"] = timing
            if cancel is not None:
                with self.active_lock:
                    self.active.pop(request_id, None)
        self.send(message)
    def dispatch(self, request: dict, cancel: threading.Event | None = None):
        operation = request["op"]
        cancel = self.closed if cancel is None else cancel
        if operation == "hello":
            try:
                edge_executable()
                edge = True
            except OSError:
                edge = False
            return {"version": 1, "downloadRoot": str(self.home / "pixiv"),
                    "checks": {"edge": edge}}
        if operation == "networkGet":
            return {**self.network.wire(), "recovered": self.network_recovered}
        if operation == "networkSet":
            route = NetworkRoute.from_wire(request.get("route"))
            save_route(self.home, route)
            self.network, self.network_recovered = route, False
            return self.network.wire()
        if operation == "networkProbe":
            return diagnose(NetworkRoute.from_wire(request.get("route")), cancel)
        if operation == "updateCheck":
            return self.updates.check(request.get("current"), request.get("previews"), cancel)
        if operation == "updateVerify":
            return self.updates.verify(request.get("path"), request.get("tag"), cancel)
        if operation == "cacheStats":
            return self.preview_cache.snapshot()
        if operation == "cacheLimit":
            return self.preview_cache.configure(request.get("bytes"))
        if operation == "cacheClear":
            return self.preview_cache.clear(request.get("category"))
        if operation == "duplicates":
            return duplicate_groups(Path(request["first"]), Path(request["second"]), cancel,
                                    excluded=self.preview_cache.roots)
        if operation == "localScan":
            def emit(items):
                self.send({"id": request["id"], "batch": items})
            return scan_local_batches(
                Path(request["directory"]), cancel, emit, excluded=self.preview_cache.roots,
            )
        if operation == "localPreview":
            return local_preview(
                Path(request["path"]), request.get("maxEdge"), self.local_cache,
                manager=self.preview_cache, cancel=cancel,
            )
        if operation == "accountId":
            return self.gallery.account_id()
        if operation == "authStatus":
            return self.gallery.login_status()
        if operation == "switchAccount":
            self.gallery.login()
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
                if cancel.is_set():
                    raise InterruptedError("联想已取消。")
                result = self.gallery.search_tags(request.get("word"))
                if cancel.is_set():
                    raise InterruptedError("联想已取消。")
                return result
            except InterruptedError:
                raise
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
            items, more = self.gallery.works(query, page, kind, filters=filters, cancel=cancel)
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
            return serialize(self.gallery.artwork(work, cancel))
        if operation in ("pages", "detail"):
            item = PixivItem(
                path=self.gallery.cache,
                work_id=artwork_id(request["work"]),
                title=request.get("title", ""),
                author=request.get("author", ""),
            )
            pages = [serialize(page) for page in self.gallery.pages(item, cancel)]
            if operation == "detail":
                return {"work": serialize(self.gallery.artwork(item.work_id, cancel)), "pages": pages}
            return pages
        if operation == "ugoira":
            from image_organizer.core.ugoira import prepare
            work = artwork_id(request["work"])
            metadata = self.gallery._artwork(work, cancel).animation
            return prepare(self.preview_cache, work, metadata, cancel, request.get("refresh") is True)
        if operation == "image":
            url = _image_url(request.get("url"))
            if not url:
                raise ValueError("无效的 Pixiv 预览图片。")
            item = PixivItem(
                path=self.gallery._cache_path(url),
                image_url=url,
                fallback_url=_image_url(request.get("fallback")),
            )
            return str(self.gallery.image_path(item, refresh=request.get("refresh") is True, cancel=cancel))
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

            include_rating = request.get("includeRating") is True
            path = self.gallery.download(
                work, destination, progress, cancel, page_index=page_index,
                save_copy=request.get("saveCopy") is True,
                naming=request.get("naming"),
                **({"include_rating": True} if include_rating else {}),
            )
            return path if include_rating else str(path)
        raise ValueError("未知的 Pixiv 桥接请求。")

def main() -> None:
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")
    bridge = Bridge()
    bridge.image_work = ImageWork()
    with (
        ThreadPoolExecutor(max_workers=1) as session,
        ThreadPoolExecutor(max_workers=1) as downloads,
        ThreadPoolExecutor(max_workers=2) as local_images,
        ThreadPoolExecutor(max_workers=1) as local,
        ThreadPoolExecutor(max_workers=1) as suggestions,
        ThreadPoolExecutor(max_workers=1) as settings,
        ThreadPoolExecutor(max_workers=1) as diagnostics,
        ThreadPoolExecutor(max_workers=1) as updates,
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
                request["_queued_at"] = time.monotonic()
                if operation == "cancel":
                    bridge.cancel(request["id"])
                elif operation == "promote":
                    bridge.image_work.promote(request["id"])
                elif operation == "hello":
                    bridge.execute(request)
                else:
                    cancellable = operation in (
                        "download", "localScan", "duplicates", "localPreview", "image", "searchTags", "artwork", "detail", "works", "ugoira", "networkProbe", "updateCheck", "updateVerify",
                    )
                    cancel = bridge.register(request["id"]) if cancellable else None
                    full_local = operation == "localPreview" and request.get("maxEdge") is None
                    if operation == "image" or full_local:
                        bridge.image_work.add(
                            request["id"], full_local or request.get("foreground") is True,
                            lambda task=request, token=cancel: bridge.execute(task, token),
                        )
                        continue
                    worker = {
                        "localPreview": local_images, "localScan": local, "duplicates": local, "download": downloads,
                        "searchTags": suggestions, "ugoira": local_images, "cacheStats": settings,
                        "cacheLimit": settings, "cacheClear": settings, "networkGet": settings,
                        "networkSet": settings, "networkProbe": diagnostics,
                        "updateCheck": updates, "updateVerify": updates,
                    }.get(operation, session)
                    worker.submit(bridge.execute, request, cancel)
        finally:
            bridge.stop()
            for worker in (session, downloads, local_images, local, suggestions, settings, diagnostics, updates):
                worker.shutdown(wait=False, cancel_futures=True)

if __name__ == "__main__":
    main()
