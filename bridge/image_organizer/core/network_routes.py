"""Pixure-only network routing; no system or environment modifications."""
from __future__ import annotations

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from ipaddress import IPv6Address
import json
import os
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener, proxy_bypass

_BAD_PROXY = "请输入无账号密码的 HTTP 代理地址，例如 127.0.0.1:8080。"
_HOST_LABEL = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
_HOST = re.compile(rf"{_HOST_LABEL}(?:\.{_HOST_LABEL})*", re.I | re.ASCII)
_ADDRESS = re.compile(r"(?:http://)?(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\]):[0-9]{1,5}", re.ASCII)


def _proxy_address(value) -> str:
    if not isinstance(value, str):
        raise ValueError(_BAD_PROXY)
    entered = value.strip()
    if len(entered) > 260 or _ADDRESS.fullmatch(entered) is None:
        raise ValueError(_BAD_PROXY)
    try:
        url = urlsplit(entered if entered.startswith("http://") else f"http://{entered}")
        host, port = url.hostname, url.port
        if not host or port is None or port < 1:
            raise ValueError
        if ":" in host:
            host = f"[{IPv6Address(host).compressed}]"
        elif len(host) > 253 or _HOST.fullmatch(host) is None:
            raise ValueError
        return f"http://{host}:{port}"
    except ValueError:
        raise ValueError(_BAD_PROXY) from None


@dataclass(frozen=True)
class NetworkRoute:
    mode: str = "system"
    server: str | None = None

    @classmethod
    def from_wire(cls, payload) -> NetworkRoute:
        if not isinstance(payload, dict):
            raise ValueError("无效的网络设置。")
        mode = payload.get("mode")
        if mode not in ("system", "direct", "manual"):
            raise ValueError("无效的网络模式。")
        return cls(mode, _proxy_address(payload.get("server")) if mode == "manual" else None)

    def wire(self) -> dict:
        return {"mode": self.mode, "server": self.server}

    def edge_args(self) -> list[str]:
        if self.mode == "direct":
            return ["--no-proxy-server"]
        if self.mode == "manual":
            return [f"--proxy-server={self.server}"]
        return []


_DEFAULT_ROUTE = NetworkRoute()
_ACTIVE_ROUTE = ContextVar("pixure_network_route", default=_DEFAULT_ROUTE)


def active_route() -> NetworkRoute:
    return _ACTIVE_ROUTE.get()


@contextmanager
def using_route(route: NetworkRoute):
    token = _ACTIVE_ROUTE.set(route)
    try:
        yield
    finally:
        _ACTIVE_ROUTE.reset(token)


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class ProxyCredentialsExcluded(OSError):
    """An anonymous check cannot use a proxy URL containing credentials."""


class _AnonymousProxyHandler(ProxyHandler):
    def proxy_open(self, req, proxy, proxy_type):
        authority = proxy.split("://", 1)[-1].split("/", 1)[0]
        if "@" in authority:
            if req.host and proxy_bypass(req.host):
                return None
            raise ProxyCredentialsExcluded()
        return super().proxy_open(req, proxy, proxy_type)


def open_network(request, *, timeout: float, route: NetworkRoute | None = None,
                 anonymous: bool = False):
    """Keep standard TLS verification and never follow an unexpected redirect."""
    route = active_route() if route is None else route
    if route.mode == "system":
        handlers = [_NoRedirect(), *([_AnonymousProxyHandler()] if anonymous else [])]
        return build_opener(*handlers).open(request, timeout=timeout)
    opener = build_opener(ProxyHandler({}), _NoRedirect())
    if route.mode == "manual":
        # Use the exact app-selected HTTP proxy, not a system fallback. For
        # HTTPS, urllib uses CONNECT and verifies the destination certificate.
        request.set_proxy(urlsplit(route.server).netloc, "http")
    return opener.open(request, timeout=timeout)


def load_route(home: Path) -> tuple[NetworkRoute, bool]:
    path = home / "pixure_flutter" / "network.json"
    try:
        with path.open("rb") as stream:
            data = stream.read(2049)
        if len(data) > 2048:
            raise ValueError("oversize preference")
        return NetworkRoute.from_wire(json.loads(data)), False
    except FileNotFoundError:
        return _DEFAULT_ROUTE, False
    except (OSError, ValueError):
        return _DEFAULT_ROUTE, True


def save_route(home: Path, route: NetworkRoute) -> None:
    path = home / "pixure_flutter" / "network.json"
    temporary = None
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile(dir=path.parent, prefix=".network-", delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(json.dumps(route.wire(), separators=(",", ":")).encode("ascii"))
            stream.flush()
            os.fsync(stream.fileno())
        temporary.replace(path)
    except OSError:
        raise OSError("无法保存 Pixure 网络设置，原配置未变。") from None
    finally:
        if temporary is not None:
            try:
                temporary.unlink(missing_ok=True)
            except OSError:
                pass
