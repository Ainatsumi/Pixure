"""Bounded Ugoira previews. Never extract archive names into the filesystem."""
from hashlib import sha256
from http.client import HTTPException
from io import BytesIO
import json
from pathlib import Path
import re
import struct
from tempfile import NamedTemporaryFile, SpooledTemporaryFile
from urllib.parse import urlsplit
from urllib.request import Request, build_opener
from zipfile import BadZipFile, ZipFile, ZIP_DEFLATED, ZIP_STORED

from PIL import Image

from .pixiv import _NoRedirect, _check_cancel

LIMIT = 64 * 1024 * 1024


def validate(meta, work):
    if not isinstance(meta, dict):
        raise ValueError("缺少动图信息。")
    url = meta.get("src") or meta.get("originalSrc")
    parsed = urlsplit(url if isinstance(url, str) else "")
    if (parsed.scheme != "https" or parsed.netloc != "i.pximg.net"
            or not parsed.path.startswith("/img-zip-ugoira/")
            or not re.fullmatch(rf"{work}_ugoira\d+x\d+\.zip", Path(parsed.path).name)):
        raise ValueError("动图地址无效。")
    frames = meta.get("frames")
    if not isinstance(frames, list) or not 1 <= len(frames) <= 3000:
        raise ValueError("动图缺少帧或超过 3000 帧。")
    for frame in frames:
        if (not isinstance(frame, dict) or not isinstance(frame.get("file"), str)
                or not re.fullmatch(r"\d+\.(?:jpg|jpeg|png|webp)", frame["file"], re.I)
                or type(frame.get("delay")) is not int or not 1 <= frame["delay"] <= 600000):
            raise ValueError("动图帧名或时长无效。")
    return url, frames


def _fetch(url, output, cancel):
    req = Request(url, headers={"Referer": "https://www.pixiv.net/"})
    with build_opener(_NoRedirect()).open(req, timeout=15) as response:
        if response.status != 200:
            raise OSError("动图请求失败。")
        while chunk := response.read(256 * 1024):
            _check_cancel(cancel)
            if output.tell() + len(chunk) > LIMIT:
                raise ValueError("动图压缩包超过 64 MiB。")
            output.write(chunk)
        length = response.headers.get("Content-Length")
        if length is not None and str(output.tell()) != length:
            raise OSError("动图传输不完整。")


def _pack(archive, frames, output, cancel):
    # The player reads a length-prefixed sequence of still images in metadata order.
    digest = sha256()
    with ZipFile(archive) as bundle:
        if len(bundle.infolist()) != len(set(bundle.namelist())) or len(bundle.infolist()) > 3000:
            raise ValueError("动图包目录异常。")
        for frame in frames:
            _check_cancel(cancel)
            info = bundle.getinfo(frame["file"])
            if (info.compress_type not in (ZIP_STORED, ZIP_DEFLATED) or info.flag_bits & 1
                    or not 0 < info.file_size <= 12 * 1024 * 1024
                    or output.tell() + info.file_size + 4 > LIMIT):
                raise ValueError("动图帧格式不支持或总大小超过 64 MiB。")
            raw = bundle.read(info)
            with Image.open(BytesIO(raw)) as image:
                if image.format not in ("JPEG", "PNG", "WEBP") or image.width * image.height > 16000000:
                    raise ValueError("动图画幅过大或格式不支持。")
                image.verify()
            for block in (struct.pack(">I", len(raw)), raw):
                output.write(block)
                digest.update(block)
    output.write(digest.digest())


def _valid(path):
    if not path.is_file() or not 32 < path.stat().st_size <= LIMIT + 32:
        return False
    data = path.read_bytes()
    return sha256(memoryview(data)[:-32]).digest() == data[-32:]


def prepare(cache, work, metadata, cancel=None, refresh=False):
    url, frames = validate(metadata, work)
    key = sha256(json.dumps([url, frames], sort_keys=True).encode()).hexdigest()
    with cache.use("ugoira", key) as path:
        _check_cancel(cancel)
        if refresh or not _valid(path):
            with NamedTemporaryFile(dir=path.parent, delete=False) as output:
                staged = Path(output.name)
                try:
                    with SpooledTemporaryFile(max_size=4194304, dir=path.parent) as archive:
                        _fetch(url, archive, cancel)
                        _pack(archive, frames, output, cancel)
                    _check_cancel(cancel)
                    output.close()
                    staged.replace(path)
                except (HTTPException, KeyError, BadZipFile, Image.DecompressionBombError) as error:
                    raise OSError("动图数据不完整，请重新加载。") from error
                finally:
                    output.close()
                    staged.unlink(missing_ok=True)
        return {"path": str(path), "delays": [frame["delay"] for frame in frames]}
