"""Metadata and on-demand image cache for the Pixiv gallery."""

from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime
from hashlib import sha256
import json
from pathlib import Path
import re
import tempfile
import threading
import time
from urllib.parse import quote, urlencode, urlsplit
from urllib.error import HTTPError
from urllib.request import Request, build_opener

from PIL import Image

from .edge_session import open_login, open_tab
from .models import ImageItem
from .pixiv import (
    PixivLoginRequired, _ID, _NoRedirect, _PIXIV, _check_cancel, _read_artwork, artwork_id,
    _settings_login_status, download_work, is_login_page, login_automatically, read_login_status,
)

_ILLUSTRATION_RANKS = {"daily", "weekly", "monthly", "rookie", "daily_r18", "weekly_r18"}
_COMBINED_RANKS = {"original", "male", "female", "male_r18", "female_r18"}
RANKING_MODES = _ILLUSTRATION_RANKS | _COMBINED_RANKS


class PixivRankingRestricted(OSError):
    def __init__(self):
        super().__init__("当前 Pixiv 账号无法访问此 R-18 榜单。请在 Pixiv 网页查看账号的显示设置。")


@dataclass
class PixivItem(ImageItem):
    work_id: str = ""
    title: str = ""
    author: str = ""
    author_id: str = ""
    tags: tuple[str, ...] = ()
    page_count: int = 1
    image_url: str = ""
    fallback_url: str = ""
    thumbnail_url: str = ""
    page_index: int = 0

    @property
    def name(self):
        return self.title

    @property
    def source_url(self):
        return f"{_PIXIV}/artworks/{self.work_id}"

    def key(self):
        return f"pixiv:{self.work_id}:{self.page_index}"


@dataclass(frozen=True)
class PixivArtist:
    id: str
    name: str
    avatar: str


def _image_url(url):
    if not isinstance(url, str):
        return ""
    parsed = urlsplit(url or "")
    return url if parsed.scheme == "https" and parsed.netloc == "i.pximg.net" else ""


def _cover_url(url):
    """Use the proportional 480px CDN variant when Pixiv supplies a square crop."""
    path = urlsplit(url).path
    match = re.fullmatch(
        r"(?:/c/[^/]+)?/(?:img-master|custom-thumb)(/img/(?:\d+/){6}\d+_p\d+)"
        r"_(?:square|custom|master)1200\.jpg", path,
    )
    if match:
        return f"https://i.pximg.net/c/480x960/img-master{match[1]}_master1200.jpg"
    return url


class PixivGallery:
    def __init__(self, home: Path):
        self.profile = home / "pixiv-edge"
        self.cache = home / "thumbs" / "pixiv"
        self._session = threading.Lock()
        self._metadata = {}
        self._author_ids = {}

    def login(self):
        with self._session:
            open_login(self.profile)
            self._metadata.clear()
            self._author_ids.clear()

    def login_status(self):
        with self._session:
            return read_login_status(self.profile)

    def monitored_login(self, cancel):
        with self._session:
            status = login_automatically(self.profile, cancel)
            self._metadata.clear()
            self._author_ids.clear()
            return status

    @contextmanager
    def _list_tab(self, landing="/ranking.php?mode=daily&content=illust"):
        with self._session, open_tab(self.profile) as browser:
            if browser.call("Page.navigate", url=f"{_PIXIV}{landing}").get("errorText"):
                raise OSError("无法连接 Pixiv，请检查网络。")
            for _ in range(56):
                ready = browser.evaluate(
                    "document.readyState !== 'loading' ? location.origin + location.pathname : ''"
                )
                if is_login_page(ready):
                    raise PixivLoginRequired()
                if isinstance(ready, str) and ready.startswith(f"{_PIXIV}/"):
                    break
                time.sleep(.25)
            else:
                raise OSError("Pixiv 页面未加载，请检查网络或登录状态。")
            yield browser

    @staticmethod
    def _list_json(browser, path, *, bookmark_post=None, fresh=False, restricted_ranking=False):
        result = browser.evaluate(
            """(async (path, post, fresh) => {
                    const options = {signal: AbortSignal.timeout(7000)};
                    if (fresh) options.cache = "no-store";
                    if (post) {
                        const meta = document.querySelector('meta[name="global-data"]');
                        const next = document.getElementById("__NEXT_DATA__");
                        let token;
                        try { token = JSON.parse(meta?.content || "{}").token; } catch {}
                        if (!token) {
                            try {
                                const state = JSON.parse(next.textContent).props.pageProps.serverSerializedPreloadedState;
                                token = JSON.parse(state).api.token;
                            } catch {}
                        }
                        if (typeof token !== "string" || !token) return {missingToken: true};
                        options.method = "POST";
                        options.mode = "same-origin";
                        options.headers = {"Content-Type": post[0], "X-CSRF-TOKEN": token};
                        options.body = post[1];
                    }
                    try {
                        const response = await fetch(path, options);
                        if (response.redirected) {
                            const target = new URL(response.url);
                            if (target.origin !== location.origin || target.pathname === "/login.php")
                                return {redirect: target.origin + target.pathname};
                        }
                        if (!response.ok || !response.headers.get("content-type")?.includes("json"))
                            return {status: response.status};
                        return await response.json();
                    } catch {
                        return {network: true};
                    }
            })(%s, %s, %s)""" % (json.dumps(path), json.dumps(bookmark_post), json.dumps(fresh))
        )
        if not isinstance(result, dict) or result.get("network"):
            raise OSError("Pixiv 请求超时或连接中断。")
        if result.get("status") == 429:
            raise OSError("Pixiv 请求过于频繁，请稍后重试。")
        if result.get("status") == 401 or is_login_page(result.get("redirect")):
            raise PixivLoginRequired()
        if restricted_ranking and result.get("status") == 403:
            raise PixivRankingRestricted()
        if result.get("missingToken"):
            raise OSError("无法获取 Pixiv 收藏凭据，请重试或使用 Edge 重新登录。")
        if result.get("status") or result.get("error") or result.get("redirect"):
            if bookmark_post is not None:
                raise OSError("Pixiv 未接受收藏操作，请检查登录状态后重试。")
            raise OSError("无法读取 Pixiv 列表，请检查访问权限。")
        return result

    def works(self, query: str, page: int, kind: str | None = None):
        kind = kind or ("search" if query else "daily")
        restricted = kind in RANKING_MODES and kind.endswith("_r18")
        landing = "/bookmark.php" if restricted else "/ranking.php?mode=daily&content=illust"
        with self._list_tab(landing) as browser:
            if kind == "author":
                rows, more = self._author_works(browser, query, page)
            elif kind in {"search", "tag"}:
                exact_tag = kind == "tag"
                params = urlencode({"word": query, "order": "date_d", "mode": "all", "p": page,
                                    "s_mode": "s_tag_full" if exact_tag else "s_tag",
                                    "type": "all" if exact_tag else "illust"})
                endpoint = "artworks" if exact_tag else "illustrations"
                result = self._list_json(browser, f"/ajax/search/{endpoint}/{quote(query, safe='')}?{params}")
                search = (result.get("body") or {}).get("illustManga" if exact_tag else "illust") or {}
                rows = search.get("data", [])
                more = len(rows) >= 60 and int(search.get("total") or page * 60 + 1) > page * 60
            else:
                if kind not in RANKING_MODES:
                    raise ValueError("未知的 Pixiv 榜单类型。")
                if restricted:
                    self._own_user(browser)
                content = "all" if kind in _COMBINED_RANKS else "illust"
                params = urlencode({"mode": kind, "content": content, "p": page, "format": "json"})
                result = self._list_json(browser, f"/ranking.php?{params}",
                                         fresh=restricted, restricted_ranking=restricted)
                rows = result.get("contents")
                if result.get("mode") != kind or not isinstance(rows, list):
                    raise OSError("Pixiv 返回的榜单与所选类型不符，请重试。")
                more = bool(result.get("next"))
        return self._list_items(rows), more

    @staticmethod
    def _own_user(browser):
        # Pixiv redirects its legacy bookmarks entry to the active account's own page.
        route = re.compile(rf"{re.escape(_PIXIV)}/(?:[a-z]{{2}}(?:-[a-z]{{2}})?/)?"
                           rf"users/({_ID})/bookmarks/artworks/?$")
        for _ in range(30):
            ready = browser.evaluate("document.readyState !== 'loading' ? location.origin + location.pathname : ''")
            if is_login_page(ready):
                raise PixivLoginRequired()
            match = route.fullmatch(ready or "")
            if match:
                return match[1]
            if isinstance(ready, str) and re.fullmatch(rf"{re.escape(_PIXIV)}/(?:[a-z]{{2}}/?)?", ready):
                break
            time.sleep(.25)
        if _settings_login_status(browser) == "signed_out":
            raise PixivLoginRequired()
        raise OSError("无法确认当前 Pixiv 账号，请重试或使用 Edge 重新登录。")

    def personal(self, kind, visibility, page, expected_owner):
        bookmarks = kind == "bookmarks"
        size = 48 if bookmarks else 24
        endpoint = "illusts/bookmarks" if bookmarks else "following"
        key = "works" if bookmarks else "users"
        with self._list_tab("/bookmark.php") as browser:
            owner = self._own_user(browser)
            if expected_owner != owner:
                page = 1
            offset = (page - 1) * size
            params = urlencode({"tag": "", "offset": offset, "limit": size,
                                "rest": "hide" if visibility == "private" else "show"})
            result = self._list_json(browser, f"/ajax/user/{owner}/{endpoint}?{params}")
        body = result.get("body")
        rows = body.get(key) if isinstance(body, dict) else None
        total = body.get("total") if isinstance(body, dict) else None
        if not isinstance(rows, list) or type(total) is not int or total < 0:
            raise OSError("Pixiv 返回的账号列表不完整，请重试。")
        items = self._list_items(rows) if bookmarks else self._artists(rows)
        return owner, page, items, bool(rows) and offset + len(rows) < total

    def _bookmark_state(self, browser, owner, work):
        body = self._list_json(browser, f"/ajax/illust/{work}", fresh=True).get("body")
        if not isinstance(body, dict) or "bookmarkData" not in body:
            raise OSError("Pixiv 返回的收藏状态不完整，请重试。")
        bookmark = body["bookmarkData"]
        if bookmark is None:
            return {"owner": owner, "id": None, "visibility": None}
        if isinstance(bookmark, dict):
            identifier = str(bookmark.get("id") or "")
            private = bookmark.get("private")
            if re.fullmatch(_ID, identifier) and type(private) is bool:
                return {"owner": owner, "id": identifier, "visibility": "private" if private else "public"}
        raise OSError("Pixiv 返回的收藏状态不完整，请重试。")

    def bookmark(self, work):
        with self._list_tab("/bookmark.php") as browser:
            return self._bookmark_state(browser, self._own_user(browser), work)

    def set_bookmark(self, work, expected_owner, expected_id, visibility):
        with self._list_tab("/bookmark.php") as browser:
            owner = self._own_user(browser)
            if owner != expected_owner:
                raise ValueError("Pixiv 账号已切换，请重新读取收藏状态。")
            current = self._bookmark_state(browser, owner, work)
            if current["visibility"] == visibility or current["id"] != expected_id:
                return current
            if visibility is None:
                action = "delete"
                post = ("application/x-www-form-urlencoded", urlencode({"bookmark_id": expected_id}))
            else:
                action = "add"
                post = ("application/json", json.dumps({
                    "illust_id": int(work), "restrict": int(visibility == "private"), "tags": [], "comment": "",
                }))
            try:
                self._list_json(browser, f"/ajax/illusts/bookmarks/{action}", bookmark_post=post)
            except PixivLoginRequired:
                raise
            except OSError:
                # A connection can fail after Pixiv has already applied the POST.
                reconciled = self._bookmark_state(browser, owner, work)
                if reconciled["visibility"] != visibility:
                    raise
                return reconciled
            return self._bookmark_state(browser, owner, work)

    @staticmethod
    def _artists(rows):
        artists = []
        for row in rows:
            if isinstance(row, dict):
                user = str(row.get("userId") or "")
                name = row.get("userName")
                if re.fullmatch(_ID, user) and isinstance(name, str) and name:
                    artists.append(PixivArtist(user, name, _image_url(row.get("profileImageUrl"))))
        return artists

    def _author_works(self, browser, author, page):
        base = f"/ajax/user/{author}/profile"
        snapshot = self._author_ids.get(author) if page > 1 else None
        if snapshot is None:
            body = self._list_json(browser, f"{base}/all").get("body")
            if not isinstance(body, dict):
                raise OSError("无法读取这位作者的作品列表。")
            categories = {
                work: category
                for category, key in (("illust", "illusts"), ("manga", "manga"))
                for work in (body.get(key) or {})
                if re.fullmatch(_ID, work)
            }
            snapshot = sorted(categories.items(), key=lambda item: int(item[0]), reverse=True)
        size = 30
        batch = snapshot[(page - 1) * size:page * size]
        rows = {}
        for category in ("illust", "manga"):
            params = [("ids[]", work) for work, work_type in batch if work_type == category]
            if not params:
                continue
            params.extend([("work_category", category), ("is_first_page", "1" if page == 1 else "0")])
            result = self._list_json(browser, f"{base}/illusts?{urlencode(params)}")
            works = (result.get("body") or {}).get("works")
            if not isinstance(works, dict):
                raise OSError("无法读取这一页作者作品。")
            rows.update(works)
        self._author_ids.pop(author, None)
        self._author_ids[author] = snapshot
        if len(self._author_ids) > 8:
            self._author_ids.pop(next(iter(self._author_ids)))
        return [rows[work] for work, _ in batch if work in rows], len(snapshot) > page * size

    def _list_items(self, rows):
        items = []
        for row in rows:
            if not isinstance(row, dict):
                continue
            work = str(row.get("id") or row.get("illust_id") or "")
            cover = _image_url(row.get("url"))
            if not work.isascii() or not work.isdecimal() or not cover:
                continue
            if row.get("isMasked") or row.get("is_masked") or str(row.get("illustType", row.get("illust_type"))) == "2":
                continue
            thumbnail = _cover_url(cover)
            stamp = row.get("createDate") or row.get("illust_upload_timestamp") or ""
            try:
                date = datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
            except (AttributeError, ValueError):
                date = 0
            items.append(PixivItem(
                path=self._cache_path(thumbnail), work_id=work, title=row.get("title") or work,
                author=row.get("userName") or row.get("user_name") or "",
                page_count=int(row.get("pageCount") or row.get("illust_page_count") or 1),
                image_url=thumbnail, fallback_url=cover if thumbnail != cover else "",
                width=int(row.get("width") or 0), height=int(row.get("height") or 0), mtime=date,
            ))
        return items

    def _cache_path(self, url):
        return self.cache / sha256(url.encode("utf-8")).hexdigest()

    def image_path(self, item):
        if not isinstance(item, PixivItem):
            return item.path
        if item.path.is_file():
            return item.path
        self.cache.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as output:
            staged = Path(output.name)
            try:
                try:
                    data = self._read_image(item.image_url)
                except HTTPError as error:
                    if error.code != 404 or not item.fallback_url:
                        raise
                    data = self._read_image(item.fallback_url)
                output.write(data)
                output.close()
                with Image.open(staged) as image:
                    image.verify()
                if not item.path.is_file():
                    try:
                        staged.replace(item.path)
                    except PermissionError:
                        if not item.path.is_file():
                            raise
            finally:
                output.close()
                staged.unlink(missing_ok=True)
        return item.path

    @staticmethod
    def _read_image(url):
        request = Request(url, headers={"Referer": f"{_PIXIV}/", "Accept": "image/*"})
        with build_opener(_NoRedirect()).open(request, timeout=12) as response:
            data = response.read(32 * 1024 * 1024 + 1)
        if len(data) > 32 * 1024 * 1024:
            raise OSError("Pixiv 预览图片过大。")
        return data

    def _artwork(self, work, cancel=None):
        with self._session:
            _check_cancel(cancel)
            if work not in self._metadata:
                self._metadata[work] = _read_artwork(self.profile, work, cancel)
                if len(self._metadata) > 64:
                    self._metadata.pop(next(iter(self._metadata)))
            return self._metadata[work]

    def artwork(self, work):
        artwork = self._artwork(work)
        cover = artwork.pages[0]
        url = _image_url(cover.preview) or cover.url
        return PixivItem(
            path=self._cache_path(url), work_id=work, title=artwork.title,
            author=artwork.author, author_id=artwork.author_id, tags=artwork.tags,
            page_count=len(artwork.pages),
            image_url=url, width=cover.width, height=cover.height,
        )

    def pages(self, item):
        work = artwork_id(item.work_id)
        pages = self._artwork(work).pages
        items = []
        for index, page in enumerate(pages):
            url = _image_url(page.preview) or page.url
            items.append(PixivItem(
                path=self._cache_path(url), work_id=work, title=item.name, author=item.author,
                width=page.width, height=page.height, image_url=url,
                thumbnail_url=_image_url(page.thumbnail), page_index=index,
            ))
        return items

    def download(self, reference, destination, progress, cancel, *, page_index=None):
        work = artwork_id(reference)
        progress(0, 0, f"正在读取 Pixiv 作品 {work}…")
        pages = self._artwork(work, cancel).pages
        return download_work(work, destination, self.profile, progress, cancel,
                             page_index=page_index, pages=pages)
