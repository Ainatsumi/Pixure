"""Windows Edge session used by the Pixiv source."""

from __future__ import annotations

import base64
from contextlib import contextmanager

from .network_routes import active_route
from .performance import record
import hashlib
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import time


def edge_executable() -> Path:
    for variable in ("PROGRAMFILES(X86)", "PROGRAMFILES", "LOCALAPPDATA"):
        if root := os.environ.get(variable):
            candidate = Path(root) / "Microsoft/Edge/Application/msedge.exe"
            if candidate.is_file():
                return candidate
    raise OSError("找不到 Microsoft Edge，请检查 Windows 上的 Edge 安装。")


@contextmanager
def _lock_profile(profile: Path):
    import msvcrt

    profile.mkdir(parents=True, exist_ok=True)
    with (profile / "organizer.lock").open("a+b") as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise BlockingIOError("Pixiv 浏览器会话正在使用，请稍后重试。") from error
        yield


def _edge_args(profile: Path) -> list[str]:
    return [
        str(edge_executable()),
        f"--user-data-dir={profile.resolve()}",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-background-mode",
        *active_route().edge_args(),
    ]


def open_login(profile: Path) -> None:
    with _lock_profile(profile):
        _clear_previous_session(profile / "DevToolsActivePort")
        login = subprocess.run(
            [*_edge_args(profile), "--new-window", "https://www.pixiv.net/login.php"],
        )
        if login.returncode:
            raise OSError("无法打开 Pixiv 登录窗口。")


def _debug_json(port: int, path: str):
    connection = HTTPConnection("127.0.0.1", port, timeout=1)
    try:
        connection.request("GET", path)
        return json.load(connection.getresponse())
    finally:
        connection.close()


def _wait_for_tab(process: subprocess.Popen, port_file: Path) -> tuple[int, str]:
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        # Edge can hand off startup to a browser process and exit successfully.
        if process.poll() not in (None, 0):
            break
        try:
            port = int(port_file.read_text(encoding="ascii").splitlines()[0])
            for tab in _debug_json(port, "/json/list"):
                if tab.get("type") == "page" and tab.get("url") == "about:blank":
                    target = tab["id"]
                    if target.isalnum():
                        return port, f"/devtools/page/{target}"
        except (OSError, ValueError, IndexError):
            pass
        time.sleep(0.15)
    raise OSError("无法启动 Pixiv 浏览器会话。请关闭专用 Edge 窗口后重试。")


class _DevTools:
    """Small WebSocket client for Edge's local JSON DevTools connection."""

    def __init__(self, sock: socket.socket, reader):
        self.sock = sock
        self.reader = reader
        self.sequence = 0

    @classmethod
    @contextmanager
    def connect(cls, port: int, path: str, *, timeout: float = 20):
        with socket.create_connection(("127.0.0.1", port), timeout=timeout) as sock, sock.makefile("rb") as reader:
            key = base64.b64encode(os.urandom(16)).decode("ascii")
            handshake = (
                f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
            )
            sock.sendall(handshake.encode("ascii"))
            status = reader.readline(8192).split()
            headers = {}
            while (line := reader.readline(8192)) not in (b"", b"\r\n"):
                name, _, value = line.partition(b":")
                headers[name.lower()] = value.strip()
            # RFC 6455 WebSocket handshake, not a password hash.
            digest = hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
            if status[1:2] != [b"101"] or headers.get(b"sec-websocket-accept") != base64.b64encode(digest):
                raise OSError("无法连接 Edge 本地会话。")
            yield cls(sock, reader)

    def _send(self, opcode: int, payload: bytes) -> None:
        size = len(payload)
        length = bytes([size]) if size < 126 else b"\x7e" + struct.pack("!H", size)
        mask = os.urandom(4)
        encoded = bytes(value ^ mask[i % 4] for i, value in enumerate(payload))
        self.sock.sendall(bytes([0x80 | opcode, length[0] | 0x80]) + length[1:] + mask + encoded)

    def _read(self, size: int) -> bytes:
        data = self.reader.read(size)
        if len(data) != size:
            raise EOFError("Edge 已断开连接。")
        return data

    def _receive(self) -> dict:
        message = bytearray()
        while True:
            first, second = self._read(2)
            opcode, size = first & 15, second & 127
            if size == 126:
                size, = struct.unpack("!H", self._read(2))
            elif size == 127:
                size, = struct.unpack("!Q", self._read(8))
            if size + len(message) > 8 * 1024 * 1024 or second & 128:
                raise OSError("Edge 返回了无效的消息。")
            payload = self._read(size)
            if opcode == 8:
                raise EOFError("Edge 已断开连接。")
            if opcode == 9:
                self._send(10, payload)
            elif opcode in (0, 1):
                message.extend(payload)
                if first & 128:
                    return json.loads(message)

    def call(self, method: str, *, session_id: str | None = None, **params):
        self.sequence += 1
        request = {"id": self.sequence, "method": method, "params": params}
        if session_id is not None:
            request["sessionId"] = session_id
        self._send(1, json.dumps(request).encode("utf-8"))
        while True:
            response = self._receive()
            if response.get("id") == self.sequence:
                if "error" in response:
                    raise OSError(f"Edge 调用失败（{method}）。")
                return response.get("result", {})

    def evaluate(self, expression: str, *, session_id: str | None = None):
        response = self.call(
            "Runtime.evaluate", session_id=session_id, expression=expression,
            awaitPromise=True, returnByValue=True,
        )
        if "exceptionDetails" in response:
            raise OSError("Edge 无法读取 Pixiv 页面。")
        return response.get("result", {}).get("value")


def _browser_endpoint(port_file: Path) -> tuple[int, str] | None:
    try:
        port_text, path = port_file.read_text(encoding="ascii").splitlines()[:2]
        port = int(port_text)
    except (FileNotFoundError, ValueError):
        return None
    if not 0 < port <= 65535 or not re.fullmatch(r"/devtools/browser/[0-9a-f-]{36}", path):
        return None
    return port, path


def _close_browser(browser: _DevTools) -> None:
    try:
        browser.call("Browser.close")
    except (OSError, EOFError):
        pass


def _clear_previous_session(port_file: Path) -> None:
    """Recover Pixure's dedicated browser if its launcher exited unexpectedly."""
    endpoint = _browser_endpoint(port_file)
    if endpoint is None:
        port_file.unlink(missing_ok=True)
        return
    port, path = endpoint

    def still_running() -> bool:
        try:
            version = _debug_json(port, "/json/version")
        except (OSError, ValueError):
            return False
        # The random browser target identifies this specific session even if
        # another local service later reuses its port.
        return isinstance(version, dict) and version.get("webSocketDebuggerUrl") == f"ws://127.0.0.1:{port}{path}"

    if still_running():
        try:
            with _DevTools.connect(port, path, timeout=3) as browser:
                _close_browser(browser)
        except (OSError, EOFError):
            pass
        deadline = time.monotonic() + 5
        while still_running():
            if time.monotonic() >= deadline:
                raise OSError("上一次 Pixure 的后台浏览器仍在关闭，请稍后重试。")
            time.sleep(0.15)
        # Give Edge time to release the profile after closing the listener.
        time.sleep(0.25)
    port_file.unlink(missing_ok=True)


def _wait_for_browser(process: subprocess.Popen, port_file: Path) -> tuple[int, str] | None:
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if process.poll() is not None:
            if process.returncode == 0:
                return None
            break
        if endpoint := _browser_endpoint(port_file):
            return endpoint
        time.sleep(0.15)
    raise OSError("无法启动 Pixiv 登录窗口。请关闭专用 Edge 窗口后重试。")


def _finish_edge(process: subprocess.Popen) -> None:
    if process.poll() is None:
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=4)


def monitor_login(profile: Path, url: str, observe) -> bool:
    """Run the observer inside the dedicated visible session."""
    with _lock_profile(profile):
        port_file = profile / "DevToolsActivePort"
        _clear_previous_session(port_file)
        process = subprocess.Popen(
            [*_edge_args(profile), "--remote-debugging-port=0", "--new-window", url],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            endpoint = _wait_for_browser(process, port_file)
            if endpoint is None:
                return False
            try:
                with _DevTools.connect(*endpoint, timeout=5) as browser:
                    try:
                        return observe(process, browser)
                    except (OSError, EOFError) as error:
                        try:
                            process.wait(timeout=2)
                        except subprocess.TimeoutExpired:
                            raise error
                        return False
                    finally:
                        _close_browser(browser)
            except (OSError, EOFError):
                if process.poll() is not None:
                    return False
                raise
        finally:
            _finish_edge(process)


@contextmanager
def open_tab(profile: Path):
    queued = time.monotonic()
    with _lock_profile(profile):
        record("queueMs", queued)
        started = time.monotonic()
        port_file = profile / "DevToolsActivePort"
        _clear_previous_session(port_file)
        process = subprocess.Popen(
            [*_edge_args(profile), "--headless=new", "--remote-debugging-port=0", "about:blank"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW,
        )
        try:
            port, path = _wait_for_tab(process, port_file)
            with _DevTools.connect(port, path) as browser:
                record("edgeMs", started)
                try:
                    yield browser
                finally:
                    _close_browser(browser)
        finally:
            _finish_edge(process)
