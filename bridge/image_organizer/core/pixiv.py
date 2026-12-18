"""Download one Pixiv work through the user's dedicated Edge session."""

from __future__ import annotations

from dataclasses import dataclass
from http.client import HTTPException
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from PIL import Image

from .performance import record
from .edge_session import monitor_login, open_tab
from .library import IMAGE_EXTS

_PIXIV = "https://www.pixiv.net"
_ACCOUNT_SETTINGS = f"{_PIXIV}/setting_user.php"
_ACCOUNT_INDICATOR = """(() => {
    if (document.readyState === "loading" || location.origin !== "https://www.pixiv.net")
        return {page: location.origin + location.pathname};
    const paths = new Set([...document.links].map(link => new URL(link.href))
        .filter(url => url.origin === location.origin).map(url => url.pathname));
    return {
        page: location.origin + location.pathname,
        signedIn: paths.has("/logout.php"),
        guest: paths.has("/login.php") && paths.has("/signup.php")
    };
})()"""
_ID = r"[1-9][0-9]{0,15}"


class PixivLoginRequired(OSError):
    def __init__(self) -> None:
        super().__init__("Pixiv 要求登录。请登录后重试。")


def is_login_page(value: object) -> bool:
    if not isinstance(value, str):
        return False
    url = urlsplit(value)
    if url.scheme != "https":
        return False
    if url.netloc == "accounts.pixiv.net":
        return url.path.rstrip("/") == "/login"
    return url.netloc == "www.pixiv.net" and url.path == "/login.php"


def _account_status(indicator: object) -> str:
    if not isinstance(indicator, dict):
        return "unknown"
    page = indicator.get("page")
    if is_login_page(page):
        return "signed_out"
    if page in (_ACCOUNT_SETTINGS, f"{_PIXIV}/settings/account") and indicator.get("signedIn") is True:
        return "signed_in"
    if (
        isinstance(page, str)
        and re.fullmatch(rf"{re.escape(_PIXIV)}/(?:[a-z]{{2}}/?)?", page)
        and indicator.get("guest") is True
    ):
        return "signed_out"
    return "unknown"


def read_login_status(profile: Path) -> str:
    """Verify the account settings page in Edge and report only its login state."""
    with open_tab(profile) as browser:
        return _settings_login_status(browser)


def _settings_login_status(browser) -> str:
    if browser.call("Page.navigate", url=_ACCOUNT_SETTINGS).get("errorText"):
        return "unknown"
    deadline = time.monotonic() + 14
    while time.monotonic() < deadline:
        status = _account_status(browser.evaluate(_ACCOUNT_INDICATOR))
        if status != "unknown":
            return status
        time.sleep(0.25)
    return "unknown"


def login_automatically(profile: Path, cancel) -> str:
    """Verify an interactive sign-in without navigating the user's login tab."""
    login = f"{_PIXIV}/login.php?{urlencode({'return_to': _ACCOUNT_SETTINGS})}"

    def observe(process, browser) -> bool:
        try:
            verifier = browser.call("Target.createTarget", url="about:blank", background=True, hidden=True)
        except OSError:
            verifier = browser.call("Target.createTarget", url="about:blank", background=True)
        target = verifier["targetId"]
        session = browser.call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
        seen_pages = False
        active_pages = set()
        next_probe = 0.0
        started = time.monotonic()
        while process.poll() is None and not cancel.is_set():
            pages = [
                info for info in browser.call("Target.getTargets")["targetInfos"]
                if info["type"] == "page" and info["targetId"] != target and not info.get("subtype")
            ]
            now = time.monotonic()
            if not pages:
                if seen_pages:
                    return False
                if now - started >= 5:
                    raise OSError("Pixiv 登录窗口未打开。")
                cancel.wait(0.35)
                continue
            seen_pages = True
            destinations = {
                (info["targetId"], urlsplit(info["url"]).path) for info in pages
                if info["url"].startswith(f"{_PIXIV}/") and not is_login_page(info["url"])
            }
            if now >= next_probe or destinations - active_pages:
                browser.call("Page.navigate", session_id=session, url=_ACCOUNT_SETTINGS)
                next_probe = now + 8
            active_pages = destinations
            if _account_status(browser.evaluate(_ACCOUNT_INDICATOR, session_id=session)) == "signed_in":
                return True
            cancel.wait(0.35)
        return False

    if monitor_login(profile, login, observe):
        return "signed_in"
    if cancel.is_set():
        return "unknown"
    # A user may close Edge just as Pixiv finishes the sign-in redirect.
    return read_login_status(profile)


@dataclass(frozen=True)
class _Page:
    url: str
    filename: str
    width: int
    height: int
    preview: str = ""
    thumbnail: str = ""


@dataclass(frozen=True)
class _Artwork:
    title: str
    author: str
    author_id: str
    tags: tuple[str, ...]
    pages: list[_Page]
    restricted: bool = False
    animation: dict | None = None


def artwork_id(value: str) -> str:
    value = value.strip()
    if re.fullmatch(_ID, value):
        return value
    url = urlsplit(value)
    if url.scheme == "https" and url.netloc.lower() in {"pixiv.net", "www.pixiv.net"}:
        match = re.fullmatch(rf"/(?:[a-z]{{2}}/)?artworks/({_ID})/?", url.path)
        if match:
            return match[1]
    raise ValueError("请输入 Pixiv 作品链接或作品 ID。")


def _check_cancel(cancel) -> None:
    if cancel is not None and cancel.is_set():
        raise InterruptedError("已取消 Pixiv 下载。")


def _read_pages(profile: Path, work: str, cancel) -> list[_Page]:
    return _read_artwork(profile, work, cancel).pages


def _read_artwork(profile: Path, work: str, cancel) -> _Artwork:
    work_url = f"{_PIXIV}/artworks/{work}"
    with open_tab(profile) as browser:
        network = time.monotonic()
        if browser.call("Page.navigate", url=work_url).get("errorText"):
            raise OSError("无法打开 Pixiv 作品页，请检查网络连接。")
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            _check_cancel(cancel)
            ready = browser.evaluate(
                "document.readyState !== 'loading' ? location.href : ''"
            )
            if is_login_page(ready):
                raise PixivLoginRequired()
            if ready == work_url:
                break
            time.sleep(0.25)
        else:
            raise OSError("Pixiv 作品页未加载完成。请检查网络或运行 --pixiv-login。")

        endpoint = json.dumps(f"/ajax/illust/{work}")
        result = browser.evaluate(
            f"""(async () => {{
                try {{
                    const read = async path => {{
                        const res = await fetch(path, {{
                            headers: {{Accept: "application/json"}},
                            signal: AbortSignal.timeout(7000)
                        }});
                        if (res.redirected) {{
                            const target = new URL(res.url);
                            if (target.origin !== location.origin || target.pathname === "/login.php")
                                return {{redirect: target.origin + target.pathname}};
                        }}
                        if (!res.ok) return {{status: res.status}};
                        if (!res.headers.get("Content-Type")?.includes("application/json"))
                            return {{status: res.status, unexpected: true}};
                        const data = await res.json();
                        return data.error ? {{error: true}} : {{body: data.body}};
                    }};
                    const detail = await read({endpoint});
                    if (!detail.body) return detail;
                    const animated = Number(detail.body.illustType) === 2;
                    const media = await read({endpoint} + (animated ? "/ugoira_meta" : "/pages"));
                    if (!media.body) return media;
                    const pages = animated ? [detail.body] : media.body;
                    return {{
                        animation: animated ? media.body : null,
                        count: animated ? 1 : detail.body.pageCount,
                        title: detail.body.title,
                        restricted: detail.body.xRestrict !== 0,
                        author: detail.body.userName,
                        authorId: detail.body.userId,
                        tags: (detail.body.tags?.tags ?? []).map(item => item.tag),
                        pages: pages.map(page => ({{
                            url: page.urls?.original, preview: page.urls?.regular,
                            thumbnail: page.urls?.small ?? page.urls?.thumb_mini,
                            width: page.width, height: page.height
                        }}))
                    }};
                }} catch {{
                    return {{network: true}};
                }}
            }})()"""
        )
        record("networkMs", network)
    if not isinstance(result, dict) or result.get("network"):
        raise OSError("读取 Pixiv 作品超时或连接中断。")
    if result.get("status") == 429:
        raise OSError("Pixiv 请求过于频繁，请稍后手动重试。")
    if result.get("status") == 401 or is_login_page(result.get("redirect")):
        raise PixivLoginRequired()
    if result.get("status") == 404:
        raise OSError("找不到这件 Pixiv 作品，可能已删除或不可访问。")
    if result.get("status") == 403 or result.get("unexpected") or result.get("error") or result.get("redirect"):
        raise OSError("Pixiv 未提供作品信息。请确认作品可访问。")
    if "status" in result:
        raise OSError(f"读取 Pixiv 作品失败（HTTP {result['status']}）。")
    pages = result.get("pages")
    if not isinstance(pages, list) or not pages or len(pages) != result.get("count"):
        raise OSError("Pixiv 返回的页数不完整。")
    title, author = result.get("title"), result.get("author")
    author_id = str(result.get("authorId") or "")
    tags = result.get("tags")
    animation = result.get("animation")
    if animation is not None:
        from .ugoira import validate
        validate(animation, work)
        cover = pages[0]
        preview = cover.get("preview") or cover.get("thumbnail") or ""
        parsed = urlsplit(preview)
        if parsed.scheme != "https" or parsed.netloc != "i.pximg.net":
            raise OSError("动图封面地址无效。")
        frames = [_Page(preview, "", int(cover["width"]), int(cover["height"]),
                        preview, cover.get("thumbnail") or "")]
    else:
        frames = [_original_page(page, work, index) for index, page in enumerate(pages)]
    return _Artwork(
        animation=animation,
        restricted=result.get("restricted", True),
        title=title if isinstance(title, str) and title else work,
        author=author if isinstance(author, str) else "",
        author_id=author_id if re.fullmatch(_ID, author_id) else "",
        tags=tuple(dict.fromkeys(tag for tag in tags if isinstance(tag, str) and tag.strip()))
        if isinstance(tags, list) else (),
        pages=frames,
    )


def _original_page(page: dict, work: str, index: int) -> _Page:
    url = urlsplit(page.get("url") or "")
    filename = PurePosixPath(url.path).name
    width, height = page.get("width"), page.get("height")
    if (
        url.scheme != "https"
        or url.netloc != "i.pximg.net"
        or not url.path.startswith("/img-original/")
        or not re.fullmatch(rf"{work}_p{index}\.[a-zA-Z0-9]+", filename)
        or Path(filename).suffix.lower() not in IMAGE_EXTS
        or type(width) is not int
        or type(height) is not int
        or min(width, height) < 1
    ):
        raise OSError(f"Pixiv 第 {index + 1} 页缺少有效的原图信息。")
    return _Page(url.geturl(), filename, width, height,
                 page.get("preview") or "", page.get("thumbnail") or "")


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _download(page: _Page, destination: Path, cancel) -> None:
    filename = page.filename
    request = Request(page.url, headers={"Referer": f"{_PIXIV}/", "Accept": "image/*"})
    try:
        with build_opener(_NoRedirect()).open(request, timeout=15) as response, destination.open("xb") as out:
            if response.status != 200 or not response.headers.get_content_type().startswith("image/"):
                raise OSError(f"Pixiv 返回了无效图片：{filename}")
            while chunk := response.read(256 * 1024):
                _check_cancel(cancel)
                out.write(chunk)
            length = response.headers.get("Content-Length")
            if length is not None and (not length.isdecimal() or out.tell() != int(length)):
                raise OSError(f"原图传输不完整，请重试：{filename}")
    except HTTPError as error:
        raise OSError(f"下载 {filename} 失败（HTTP {error.code}）。") from error
    except URLError as error:
        raise OSError(f"下载 {filename} 时连接失败。") from error
    except HTTPException as error:
        raise OSError(f"下载 {filename} 时图片传输中断。") from error
    _verify_original(destination, page)


def _verify_original(path: Path, page: _Page) -> None:
    filename = page.filename
    try:
        with Image.open(path) as image:
            if image.size != (page.width, page.height):
                raise OSError(f"Pixiv 原图尺寸不符：{filename}")
            image.verify()
        with Image.open(path) as image:
            image.load()
    except Image.DecompressionBombError as error:
        raise OSError(f"Pixiv 原图超出 Pillow 的解码尺寸限制：{filename}") from error


def download_name(filename, naming, work, number):
    if not naming or not naming.get("template"):
        return filename
    template = naming["template"]
    if "{page}" not in template or len(template) > 100:
        raise ValueError("命名模板需包含 {page} 且不超过 100 个字符。")
    fields = {"id": work, "page": str(number + 1),
              "title": naming.get("title", "")[:40], "author": naming.get("author", "")[:30]}
    stem = re.sub(r"\{(id|page|title|author)\}", lambda m: fields[m[1]], template)
    stem = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", stem).strip(" .")
    if re.match(r"(?i)^(con|nul|aux|prn|com\d|lpt\d) *(?:\.|$)", stem):
        stem = "_" + stem
    if len(stem.encode("utf-16-le")) > 390:
        raise ValueError("生成的文件名太长，请缩短命名模板。")
    return stem + Path(filename).suffix


def download_work(value: str, output: Path, profile: Path, on_progress=None, cancel=None,
                  *, save_copy: bool = False, page_index: int | None = None, pages: list[_Page] | None = None, naming=None) -> Path:
    work = artwork_id(value)
    target = output / work
    _check_cancel(cancel)
    if pages is None:
        if on_progress:
            on_progress(0, 0, f"正在读取 Pixiv 作品 {work}…")
        pages = _read_pages(profile, work, cancel)
    if page_index is not None:
        if not 0 <= page_index < len(pages):
            raise ValueError("所选页已不存在，请重新打开作品后选页。")
        pages = [pages[page_index]]
    target.mkdir(parents=True, exist_ok=True)
    total = len(pages)
    with tempfile.TemporaryDirectory(prefix=".pixure-", dir=target) as temp:
        for done, page in enumerate(pages):
            _check_cancel(cancel)
            number = page_index if page_index is not None else done
            filename = download_name(page.filename, naming, work, number)
            destination = target / filename
            if on_progress:
                on_progress(done, total, f"正在处理 {filename}")
            if not _matches(destination, page, work, number):
                staged = Path(temp) / filename
                _download(page, staged, cancel)
                _check_cancel(cancel)
                receipt = _receipt(staged, page, work, number)
                _check_cancel(cancel)
                for suffix in range(1000):
                    try:
                        if os.name == "nt":
                            staged.rename(destination)
                        else:
                            os.link(staged, destination)
                        break
                    except FileExistsError:
                        if destination.is_file() and _receipt(destination, page, work, number) == receipt:
                            break
                        if not save_copy:
                            raise FileExistsError(f"同名文件与原图不同，已保留原文件：{filename}")
                        destination = target / f"{staged.stem} ({suffix + 1}){staged.suffix}"
                else:
                    raise FileExistsError("同名文件过多，请更换保存目录。")
                record = Path(temp) / "receipt.json"
                record.write_text(json.dumps(receipt), encoding="utf-8")
                record.replace(_record_path(destination))
            if on_progress:
                on_progress(done + 1, total, f"已保存 {filename}")
    return target


def _record_path(path):
    return path.with_name(f".{path.name}.pixure.json")


def _receipt(path, page, work, number):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        while chunk := stream.read(256 * 1024):
            digest.update(chunk)
    return dict(work=work, page=number + 1, source=page.url,
                size=path.stat().st_size, sha256=digest.hexdigest())


def _matches(path, page, work, number):
    try:
        saved = json.loads(_record_path(path).read_text(encoding="utf-8"))
        return path.is_file() and saved == _receipt(path, page, work, number)
    except (OSError, ValueError):
        return False
