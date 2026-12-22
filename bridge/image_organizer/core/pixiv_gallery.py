"""Metadata and on-demand image cache for the Pixiv gallery."""

from contextlib import contextmanager
from dataclasses import dataclass
from datetime import date, datetime
from hashlib import sha256
import json
from pathlib import Path
import re
import tempfile
import threading
import time
from urllib.parse import quote, urlencode, urlsplit
from urllib.error import HTTPError
from urllib.request import Request

from PIL import Image

from .edge_session import open_login, open_tab
from .models import ImageItem
from .network_routes import open_network
from .preview_cache import PreviewCache
from .performance import record, span, timed
from .pixiv import (
    PixivLoginRequired, _ID, _PIXIV, _check_cancel, _read_artwork, artwork_id,
    _settings_login_status, download_work, is_login_page, login_automatically, read_login_status,
)

_ILLUSTRATION_RANKS = {"daily", "weekly", "monthly", "rookie", "daily_r18", "weekly_r18"}
_COMBINED_RANKS = {"original", "male", "female", "male_r18", "female_r18"}
RANKING_MODES = _ILLUSTRATION_RANKS | _COMBINED_RANKS | {"ugoira"}
_SEARCH_TYPES = {
    "illustrations": ("illustrations", "illust", "illust"),
    "manga": ("manga", "manga", "manga"),
    "all": ("artworks", "all", "illustManga"),
}


class PixivRankingRestricted(OSError):
    def __init__(self):
        super().__init__("当前 Pixiv 账号无法访问此 R-18 榜单。请在 Pixiv 网页查看账号的显示设置。")


@dataclass(frozen=True)
class PixivSearchFilters:
    work_type: str = "illustrations"
    exact_tag: bool = False
    start: date | None = None
    end: date | None = None
    oldest: bool = False
    safe: bool = False
    exclude_ai: bool = False
    min_width: int = 0

    @classmethod
    def from_wire(cls, value):
        if value is None:
            return cls()
        if not isinstance(value, dict):
            raise ValueError("无效的 Pixiv 搜索筛选。")
        work_type = value.get("type", "illustrations")
        exact_tag = value.get("exactTag", False)
        if not isinstance(work_type, str) or work_type not in _SEARCH_TYPES or type(exact_tag) is not bool:
            raise ValueError("无效的 Pixiv 作品类型或标签筛选。")
        try:
            start = date.fromisoformat(value["start"]) if value.get("start") is not None else None
            end = date.fromisoformat(value["end"]) if value.get("end") is not None else None
        except (ValueError, TypeError) as error:
            raise ValueError("无效的 Pixiv 搜索日期。") from error
        if start is not None and end is not None and start > end:
            raise ValueError("起始日期应早于或等于结束日期。")
        flags = [value.get(key, False) for key in ("oldest", "safe", "excludeAI")]
        width = value.get("minWidth", 0)
        if any(type(flag) is not bool for flag in flags) or type(width) is not int or width not in (0, 1200, 1800, 3000):
            raise ValueError("无效的 Pixiv 高级筛选。")
        return cls(work_type, exact_tag, start, end, *flags, width)


@dataclass
class PixivItem(ImageItem):
    work_id: str = ""
    title: str = ""
    author: str = ""
    author_id: str = ""
    tags: tuple[str, ...] = ()
    restricted: bool = False
    animated: bool = False
    preload_eligible: bool = False
    page_count: int = 1
    image_url: str = ""
    fallback_url: str = ""
    thumbnail_url: str = ""
    original_url: str = ""
    page_index: int = 0
    bookmarked: bool | None = None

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
    def __init__(self, home: Path, preview_cache=None):
        self.profile = home / "pixiv-edge"
        self.preview_cache = preview_cache if preview_cache is not None else PreviewCache(home)
        self.cache = self.preview_cache.path("pixiv", "")
        self._session = threading.Lock()
        self._metadata = {}
        self._author_ids = {}

    def login(self):
        with self._session:
            open_login(self.profile)
            self._metadata.clear()
            self._author_ids.clear()

    def account_id(self):
        with self._list_tab("/bookmark.php") as browser:
            return self._own_user(browser)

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
    def _list_tab(self, landing="/ranking.php?mode=daily&content=illust", *, cancel=None):
        queued = time.monotonic()
        with self._session:
            record("queueMs", queued)
            if cancel is not None and cancel.is_set():
                raise InterruptedError("已取消列表加载。")
            with open_tab(self.profile) as browser:
                if cancel is not None and cancel.is_set():
                    raise InterruptedError("已取消列表加载。")
                with span("networkMs"):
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
                        if cancel is None:
                            time.sleep(.25)
                        elif cancel.wait(.25):
                            raise InterruptedError("已取消列表加载。")
                    else:
                        raise OSError("Pixiv 页面未加载，请检查网络或登录状态。")
                yield browser

    @staticmethod
    @timed("networkMs")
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
            raise OSError("无法获取 Pixiv 操作凭据，请重试或使用 Edge 重新登录。")
        if result.get("status") or result.get("error") or result.get("redirect"):
            if bookmark_post is not None:
                raise OSError("Pixiv 未接受操作，请检查登录状态后重试。")
            raise OSError("无法读取 Pixiv 列表，请检查访问权限。")
        return result

    def works(self, query: str, page: int, kind: str | None = None, *, filters: PixivSearchFilters | None = None, cancel=None):
        kind = kind or ("search" if query else "daily")
        restricted = kind in RANKING_MODES and kind.endswith("_r18")
        landing = "/bookmark.php" if restricted else "/ranking.php?mode=daily&content=illust"
        with self._list_tab(landing, cancel=cancel) as browser:
            if kind == "author":
                rows, more = self._author_works(browser, query, page)
            elif kind in {"search", "tag"}:
                criteria = PixivSearchFilters("all", exact_tag=True) if kind == "tag" else filters or PixivSearchFilters()
                rows, more = self._search_works(browser, query, page, criteria)
            else:
                if kind not in RANKING_MODES:
                    raise ValueError("未知的 Pixiv 榜单类型。")
                if restricted:
                    self._own_user(browser)
                content = "all" if kind in _COMBINED_RANKS else "illust"
                mode = kind
                if kind == "ugoira":
                    mode, content = "daily", "ugoira"
                params = urlencode({"mode": mode, "content": content, "p": page, "format": "json"})
                result = self._list_json(browser, f"/ranking.php?{params}",
                                         fresh=restricted, restricted_ranking=restricted)
                rows = result.get("contents")
                if (result.get("mode") != mode or not isinstance(rows, list)
                        or (kind == "ugoira" and result.get("content") != content)):
                    raise OSError("Pixiv 返回的榜单与所选类型不符，请重试。")
                more = bool(result.get("next"))
        return self._list_items(rows), more

    def similar(self, work, remaining=None):
        if not isinstance(work, str) or not re.fullmatch(_ID, work):
            raise ValueError("无效的 Pixiv 作品 ID。")
        size = 24
        if remaining is None:
            path = f"/ajax/illust/{work}/recommend/init?limit={size}"
        else:
            if not isinstance(remaining, list) or not remaining or any(
                not isinstance(value, str) or not re.fullmatch(_ID, value) for value in remaining
            ):
                raise ValueError("无效的相似作品续页。")
            batch = remaining[:size]
            path = "/ajax/illust/recommend/illusts?" + urlencode({"illust_ids[]": batch}, doseq=True)
        with self._list_tab() as browser:
            body = self._list_json(browser, path).get("body")
        if not isinstance(body, dict) or not isinstance(body.get("illusts"), list):
            raise OSError("无法读取相似作品，请重试。")
        rows = {str(row.get("id")): row for row in body["illusts"] if isinstance(row, dict)}
        rows.pop(work, None)
        if remaining is None:
            ids = body.get("nextIds", [])
            if not isinstance(ids, list):
                raise OSError("无法读取相似作品的下一页，请重试。")
            seen = set(rows) | {work}
            rest = list(dict.fromkeys(str(i) for i in ids
                                      if re.fullmatch(_ID, str(i)) and str(i) not in seen))
            return self._list_items(rows.values()), rest
        return self._list_items(rows[i] for i in batch if i in rows), remaining[size:]

    @staticmethod
    @timed("networkMs")
    def search_tags(word=None):
        if word is None:
            path = "/ajax/search/suggestion?lang=zh"
        else:
            if not isinstance(word, str) or not 2 <= len(word.strip()) <= 80:
                return []
            path = "/rpc/cps.php?" + urlencode({"keyword": word, "lang": "zh"})
        request = Request(_PIXIV + path, headers={"Referer": _PIXIV + "/", "User-Agent": "Mozilla/5.0"})
        with open_network(request, timeout=12) as response:
            data = json.load(response)
        if word is None:
            rows = data["body"]["popularTags"]["illust"]
            field = "tag"
        else:
            rows = data["candidates"]
            field = "tag_name"
        return list(dict.fromkeys(row[field].strip() for row in rows
                    if isinstance(row, dict) and isinstance(row.get(field), str) and row[field].strip()))

    def _search_works(self, browser, query, page, filters):
        endpoint, work_type, result_key = _SEARCH_TYPES[filters.work_type]
        params = {
            "word": query, "order": "date" if filters.oldest else "date_d",
            "mode": "safe" if filters.safe else "all", "p": page, "type": work_type,
            "s_mode": "s_tag_full" if filters.exact_tag else "s_tag",
        }
        if filters.exclude_ai:
            params["ai_type"] = 1
        if filters.min_width:
            params["wlt"] = filters.min_width
        if filters.start is not None:
            params["scd"] = filters.start.isoformat()
        if filters.end is not None:
            params["ecd"] = filters.end.isoformat()
        path = f"/ajax/search/{endpoint}/{quote(query, safe='')}?{urlencode(params)}"
        body = self._list_json(browser, path).get("body")
        search = body.get(result_key) if isinstance(body, dict) else None
        rows = search.get("data") if isinstance(search, dict) else None
        total = search.get("total") if isinstance(search, dict) else None
        if not isinstance(rows, list) or type(total) is not int or total < 0:
            raise OSError("Pixiv 返回的搜索结果不完整，请重试。")
        return rows, total > page * 60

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
            if kind == "recommendations":
                items = self._recommendations(browser)
                return owner, page, items, bool(items)
            if kind == "followUpdates":
                items, more = self._follow_updates(browser, page)
                return owner, page, items, more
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

    def _recommendations(self, browser):
        body = self._list_json(browser, "/ajax/discovery/artworks?mode=all&limit=30", fresh=True).get("body")
        recommendations = body.get("recommendedIllusts") if isinstance(body, dict) else None
        thumbnails = body.get("thumbnails") if isinstance(body, dict) else None
        rows = thumbnails.get("illust") if isinstance(thumbnails, dict) else None
        if not isinstance(recommendations, list) or not isinstance(rows, list):
            raise OSError("Pixiv 返回的推荐列表不完整，请重试。")
        items = {item.work_id: item for item in self._list_items(rows)}
        ids = dict.fromkeys(str(row.get("illustId")) for row in recommendations if isinstance(row, dict))
        ordered = [items[key] for key in ids if key in items]
        if recommendations and not ordered:
            raise OSError("本批没有可浏览的推荐作品，请重试。")
        return ordered

    def _profile(self, browser, author, owner):
        data = self._list_json(browser, f"/ajax/user/{author}?full=1", fresh=True).get("body")
        if (not isinstance(data, dict) or str(data.get("userId")) != author
                or not isinstance(data.get("name"), str) or type(data.get("isFollowed")) is not bool):
            raise OSError("无法确认作者资料和关注状态，请刷新。")
        return {"id": author, "name": data["name"], "owner": owner,
                "avatar": _image_url(data.get("imageBig")) or _image_url(data.get("image")),
                "bio": str(data.get("comment") or "").strip(), "followed": data["isFollowed"]}

    def profile_info(self, author):
        try:
            with self._list_tab("/bookmark.php") as browser:
                return self._profile(browser, author, self._own_user(browser))
        except PixivLoginRequired:
            with self._list_tab() as browser:
                return self._profile(browser, author, None)

    def set_follow(self, author, expected_owner, visibility):
        with self._list_tab("/bookmark.php") as browser:
            owner = self._own_user(browser)
            if owner != expected_owner or owner == author:
                raise ValueError("请核对当前账号和作者后刷新。")
            before = self._profile(browser, author, owner)
            adding = visibility is not None
            if before["followed"] == adding:
                return before
            if adding:
                path = "/bookmark_add.php"
                params = {"mode": "add", "type": "user", "user_id": author, "tag": "",
                          "restrict": int(visibility == "private"), "format": "json"}
            else:
                path = "/rpc_group_setting.php"
                params = {"mode": "del", "type": "bookuser", "id": author}
            try:
                self._list_json(browser, path, bookmark_post=("application/x-www-form-urlencoded", urlencode(params)))
            except PixivLoginRequired:
                raise
            except OSError:
                # Legacy endpoints may return non-JSON even for a successful change.
                result = self._profile(browser, author, owner)
                if result["followed"] != adding:
                    raise
                return result
            result = self._profile(browser, author, owner)
            if result["followed"] != adding:
                raise OSError("Pixiv 未确认关注状态变化，请刷新后重试。")
            return result

    def _follow_updates(self, browser, page):
        params = urlencode({"mode": "all", "p": page})
        body = self._list_json(browser, f"/ajax/follow_latest/illust?{params}", fresh=True).get("body")
        if not isinstance(body, dict):
            raise OSError("Pixiv 返回的关注动态不完整，请重试。")
        pagination, thumbnails = body.get("page"), body.get("thumbnails")
        ids = pagination.get("ids") if isinstance(pagination, dict) else None
        last = pagination.get("isLastPage") if isinstance(pagination, dict) else None
        rows = thumbnails.get("illust") if isinstance(thumbnails, dict) else None
        if not isinstance(ids, list) or type(last) is not bool or not isinstance(rows, list):
            raise OSError("Pixiv 返回的关注动态不完整，请重试。")
        items = {item.work_id: item for item in self._list_items(rows)}
        ordered = [items[work] for work in dict.fromkeys(map(str, ids)) if work in items]
        return ordered, not last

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
            if row.get("isMasked") or row.get("is_masked"):
                continue
            thumbnail = _cover_url(cover)
            stamp = row.get("createDate") or row.get("illust_upload_timestamp") or ""
            try:
                date = datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
            except (AttributeError, ValueError):
                date = 0
            items.append(PixivItem(
                path=self._cache_path(thumbnail), work_id=work, title=row.get("title") or work,
                animated=str(row.get("illustType", row.get("illust_type"))) == "2",
                restricted=str(row.get("xRestrict", row.get("x_restrict", 0))) != "0",
                preload_eligible=str(row.get("xRestrict", row.get("x_restrict"))) == "0",
                tags=tuple(tag for tag in (row.get("tags") or []) if isinstance(tag, str)),
                bookmarked=isinstance(row["bookmarkData"], dict) if "bookmarkData" in row else None,
                author=row.get("userName") or row.get("user_name") or "",
                page_count=int(row.get("pageCount") or row.get("illust_page_count") or 1),
                image_url=thumbnail, fallback_url=cover if thumbnail != cover else "",
                width=int(row.get("width") or 0), height=int(row.get("height") or 0), mtime=date,
            ))
        return items

    @staticmethod
    def _cache_category(url):
        return "original" if urlsplit(url).path.startswith("/img-original/") else "pixiv"

    def _cache_path(self, url):
        return self.preview_cache.path(self._cache_category(url), sha256(url.encode("utf-8")).hexdigest())

    def image_path(self, item, *, refresh=False, cancel=None):
        if not isinstance(item, PixivItem):
            return item.path
        category = self._cache_category(item.image_url)
        path = self._cache_path(item.image_url)
        if item.path != path:
            raise ValueError("无效的预览缓存路径。")
        with self.preview_cache.use(category, path.name):
            _check_cancel(cancel)
            if refresh:
                path.unlink(missing_ok=True)
            elif path.is_file():
                return path
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
                staged = Path(output.name)
                try:
                    try:
                        data = self._read_image(item.image_url, cancel)
                    except HTTPError as error:
                        if error.code != 404 or not item.fallback_url:
                            raise
                        data = self._read_image(item.fallback_url, cancel)
                    output.write(data)
                    output.close()
                    with Image.open(staged) as image:
                        image.verify()
                    with Image.open(staged) as image:
                        image.load()
                    _check_cancel(cancel)
                    if not path.is_file():
                        try:
                            staged.replace(path)
                        except PermissionError:
                            if not path.is_file():
                                raise
                finally:
                    output.close()
                    staged.unlink(missing_ok=True)
            return path
    @staticmethod
    @timed("networkMs")
    def _read_image(url, cancel=None):
        _check_cancel(cancel)
        request = Request(url, headers={"Referer": f"{_PIXIV}/", "Accept": "image/*"})
        data = bytearray()
        with open_network(request, timeout=12) as response:
            while chunk := response.read(256 * 1024):
                _check_cancel(cancel)
                data.extend(chunk)
                if len(data) > 32 * 1024 * 1024:
                    raise OSError("Pixiv 预览图片过大。")
        _check_cancel(cancel)
        return data

    def _artwork(self, work, cancel=None):
        queued = time.monotonic()
        with self._session:
            record("queueMs", queued)
            _check_cancel(cancel)
            if work not in self._metadata:
                self._metadata[work] = _read_artwork(self.profile, work, cancel)
                if len(self._metadata) > 64:
                    self._metadata.pop(next(iter(self._metadata)))
            return self._metadata[work]

    def artwork(self, work, cancel=None):
        artwork = self._artwork(work, cancel)
        cover = artwork.pages[0]
        url = _image_url(cover.preview) or cover.url
        return PixivItem(
            path=self._cache_path(url), work_id=work, title=artwork.title,
            author=artwork.author, author_id=artwork.author_id, tags=artwork.tags, restricted=artwork.restricted,
            page_count=len(artwork.pages), animated=artwork.animation is not None,
            image_url=url, width=cover.width, height=cover.height,
        )

    def pages(self, item, cancel=None):
        work = artwork_id(item.work_id)
        artwork = self._artwork(work, cancel)
        animated = getattr(artwork, "animation", None) is not None
        pages = artwork.pages
        items = []
        for index, page in enumerate(pages):
            url = _image_url(page.preview) or page.url
            items.append(PixivItem(
                path=self._cache_path(url), work_id=work, title=item.name, author=item.author,
                width=page.width, height=page.height, image_url=url,
                thumbnail_url=_image_url(page.thumbnail), original_url="" if animated else page.url, page_index=index, animated=animated,
            ))
        return items

    def download(self, reference, destination, progress, cancel, *, page_index=None, save_copy=False, naming=None, include_rating=False):
        work = artwork_id(reference)
        progress(0, 0, f"正在读取 Pixiv 作品 {work}…")
        artwork = self._artwork(work, cancel)
        if getattr(artwork, "animation", None) is not None:
            raise ValueError("动图仅支持播放，暂不提供原图下载。")
        pages = artwork.pages
        folder = download_work(work, destination, self.profile, progress, cancel,
                               page_index=page_index, pages=pages, save_copy=save_copy, naming=naming)
        if not include_rating:
            return folder
        allowed = (getattr(artwork, "restricted", None) is False and
                   not any(tag.upper() in ("R-18", "R-18G") for tag in artwork.tags))
        return {"folder": str(folder), "allowHistory": allowed}
