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
    download_work, is_login_page, login_automatically, read_login_status,
)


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


def _image_url(url):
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
    def _list_tab(self):
        with self._session, open_tab(self.profile) as browser:
            browser.call("Page.navigate", url=f"{_PIXIV}/ranking.php?mode=daily&content=illust")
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
    def _list_json(browser, path):
        result = browser.evaluate(
            """(async (path) => {
                    try {
                        const response = await fetch(path, {signal: AbortSignal.timeout(7000)});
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
            })(%s)""" % json.dumps(path)
        )
        if not isinstance(result, dict) or result.get("network"):
            raise OSError("Pixiv 请求超时或连接中断。")
        if result.get("status") == 429:
            raise OSError("Pixiv 请求过于频繁，请稍后重试。")
        if result.get("status") == 401 or is_login_page(result.get("redirect")):
            raise PixivLoginRequired()
        if result.get("status") or result.get("error") or result.get("redirect"):
            raise OSError("无法读取 Pixiv 列表，请检查访问权限。")
        return result

    def works(self, query: str, page: int, kind: str | None = None):
        kind = kind or ("search" if query else "daily")
        with self._list_tab() as browser:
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
                path = f"/ranking.php?mode={kind}&content=illust&p={page}&format=json"
                result = self._list_json(browser, path)
                rows = result.get("contents", [])
                more = bool(result.get("next"))
        return self._list_items(rows), more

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
