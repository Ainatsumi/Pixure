"""Explicit, anonymous reachability checks; only enumerated results leave the bridge."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPException
import re
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request

from .network_routes import NetworkRoute, ProxyCredentialsExcluded, open_network

# User-invoked connectivity only. Neither inspecting releases nor fetching images.
TARGETS = (
    ("pixiv", "https://www.pixiv.net/robots.txt"),
    ("images", "https://i.pximg.net/robots.txt"),
    ("github", "https://api.github.com/repos/Ainatsumi/Pixure/releases"),
)


def _status(code: int) -> tuple[str, int]:
    if code == 407:
        label = "proxyAuth"
    elif code == 401:
        label = "authentication"
    elif 200 <= code < 400:
        label = "reachable"
    else:
        label = "httpError"
    return label, code


def _failure(error: OSError, route: NetworkRoute) -> tuple[str, int | None]:
    reason = error.reason if isinstance(error, URLError) else error
    if isinstance(reason, TimeoutError):
        return "timeout", None
    if isinstance(reason, ssl.SSLError):
        return "tls", None
    # urllib may report only a status line for HTTPS CONNECT failures. Never
    # include the exception text: it can contain proxy addresses or credentials.
    text = str(reason)
    if match := re.search(r"\bTunnel connection failed:\s*(\d{3})\b", text):
        code = int(match[1])
        return ("proxyAuth" if code == 407 else "proxyError"), code
    if route.mode == "manual":
        return "proxyError", None
    return "networkError", None


def _probe_http(url: str, route: NetworkRoute, cancel) -> tuple[str, int | None]:
    if cancel.is_set():
        return "unknown", None
    try:
        request = Request(url, method="HEAD", headers={"User-Agent": "Pixure Network Check"})
        with open_network(request, timeout=5, route=route, anonymous=True) as response:
            return _status(response.status)
    except ProxyCredentialsExcluded:
        return "proxyAuth", None
    except HTTPError as error:
        error.close()
        return _status(error.code)
    except OSError as error:
        return _failure(error, route)
    except (HTTPException, ValueError):
        return ("proxyError" if route.mode == "manual" else "networkError"), None


def diagnose(route: NetworkRoute, cancel, *, targets=TARGETS) -> dict:
    def run(target):
        service, url = target
        started = time.monotonic()
        status, code = _probe_http(url, route, cancel)
        return {
            "service": service, "status": status,
            "elapsedMs": round((time.monotonic() - started) * 1000),
            "httpStatus": code,
        }

    with ThreadPoolExecutor(max_workers=3) as pool:
        return {"mode": route.mode, "results": list(pool.map(run, targets))}
