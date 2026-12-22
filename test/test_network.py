"""All network fixtures bind only to loopback; no third-party services."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import socket
import sys
from tempfile import TemporaryDirectory, mkdtemp
import threading
import time
import unittest
from unittest.mock import patch
from urllib.error import URLError
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from pixiv_bridge import Bridge
from image_organizer.core import edge_session, network_diagnostics as checks
from image_organizer.core.network_routes import NetworkRoute, active_route, load_route, open_network, save_route, using_route


@contextmanager
def service(status=204, *, redirect=None):
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_HEAD(self):
            requests.append((self.command, self.path, self.headers.get("Cookie")))
            self.send_response(status)
            if redirect:
                self.send_header("Location", redirect)
            self.end_headers()

        def do_GET(self):
            requests.append((self.command, self.path, self.headers.get("Cookie")))
            allowed = not self.path.startswith("http://") or self.path == "http://pixure-fixture.invalid/check"
            self.send_response(200 if allowed else 403)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            try:
                self.wfile.write(b"Pixure local fixture" if allowed else b"denied")
            except OSError:
                pass

        def do_CONNECT(self):
            requests.append((self.command, self.path, self.headers.get("Proxy-Authorization")))
            # A fixture never tunnels to any other host.
            self.send_response(407 if status == 407 else 403)
            self.end_headers()

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .04})
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", requests
        finally:
            server.shutdown()
            thread.join(2)


def route(mode, server=None):
    return NetworkRoute.from_wire({"mode": mode, "server": server})


class NetworkTest(unittest.TestCase):
    def test_validation_and_atomic_settings_are_private(self):
        self.assertEqual(route("manual", " LOCALHOST:08080 ").server, "http://localhost:8080")
        self.assertEqual(route("manual", "[::1]:80").server, "http://[::1]:80")
        for server in ("https://example.test:1", "http://name:pw@example.test:4",
                       "a.test:0", "a.test:65536", "a.test:80/path", "a.test:80#path",
                       "a.test:80?q=path", "a.test:80;direct://", "-bad:80", "path:80\nb.test:90",
                       "[fe80::1%1]:20"):
            with self.subTest(server=server), self.assertRaises(ValueError) as raised:
                route("manual", server)
            self.assertNotIn("pw", str(raised.exception))
        with TemporaryDirectory() as name:
            home = Path(name)
            self.assertEqual(load_route(home), (NetworkRoute(), False))
            configured = route("manual", "127.0.0.1:12345")
            save_route(home, configured)
            self.assertEqual(load_route(home), (configured, False))
            save_route(home, route("system", "never stored"))
            self.assertEqual(load_route(home), (NetworkRoute(), False))
            file = home / "pixure_flutter" / "network.json"
            self.assertNotIn("127.0.0.1", file.read_text())
            file.write_text("garbage % private text")
            self.assertEqual(load_route(home), (NetworkRoute(), True))

    def test_direct_manual_and_system_transports_do_not_change_environment(self):
        before = dict(os.environ)
        with service() as (origin, requests), service() as (proxy, forwarded):
            endpoint = origin + "/site"
            stop = threading.Event()
            self.assertEqual(checks._probe_http(endpoint, route("direct"), stop), ("reachable", 204))
            self.assertEqual(checks._probe_http(endpoint, route("manual", proxy), stop), ("reachable", 204))
            with patch.dict(os.environ, {"http_proxy": proxy, "HTTP_PROXY": proxy,
                                         "no_proxy": "", "NO_PROXY": ""}):
                self.assertEqual(checks._probe_http(endpoint, route("system"), stop), ("reachable", 204))
            self.assertEqual(requests, [("HEAD", "/site", None)])
            self.assertEqual(forwarded, [("HEAD", endpoint, None), ("HEAD", endpoint, None)])
        self.assertEqual(dict(os.environ), before)

    def test_anonymous_diagnosis_never_sends_configured_system_proxy_credentials(self):
        with service() as (origin, requests), service() as (proxy, forwarded):
            authority = proxy.removeprefix("http://")
            configured = f"http://fixture:never-send-this@{authority}"
            with patch.dict(os.environ, {"http_proxy": configured, "HTTP_PROXY": configured,
                                         "no_proxy": "", "NO_PROXY": ""}):
                report = checks._probe_http(origin + "/private", route("system"), threading.Event())
            self.assertEqual(report, ("proxyAuth", None))
            self.assertEqual(requests, [])
            self.assertEqual(forwarded, [])

    def test_closed_proxy_fails_without_fallback_and_restore_reaches_origin(self):
        with service() as (origin, requests), socket.socket() as closed:
            closed.bind(("127.0.0.1", 0))
            bad = route("manual", f"127.0.0.1:{closed.getsockname()[1]}")
            self.assertEqual(checks._probe_http(origin + "/page", bad, threading.Event()), ("proxyError", None))
            self.assertEqual(requests, [])
            with using_route(route("direct")):
                with open_network(Request(origin + "/page", method="HEAD"), timeout=3) as response:
                    self.assertEqual(response.status, 204)
            self.assertEqual(requests, [("HEAD", "/page", None)])

    def test_connect_authentication_and_redirect_without_contacting_redirect_target(self):
        with service(407) as (proxy, records), service() as (target, calls):
            # The synthetic HTTP CONNECT rejection happens before any TLS or
            # communication with a destination.
            secure = target.replace("http://", "https://")
            result = checks._probe_http(secure + "/abc", route("manual", proxy), threading.Event())
            self.assertEqual(result, ("proxyAuth", 407))
            self.assertEqual(records, [("CONNECT", target.removeprefix("http://"), None)])
            self.assertEqual(calls, [])
            with service(302, redirect=target + "/other") as (origin, requests):
                report = checks._probe_http(origin + "/first", route("direct"), threading.Event())
                self.assertEqual(report, ("reachable", 302))
                self.assertEqual(requests, [("HEAD", "/first", None)])
                self.assertEqual(calls, [])

    def test_bad_values_cannot_replace_config_and_probes_are_redacted(self):
        with TemporaryDirectory() as name, patch.dict(os.environ, {"IMAGE_ORGANIZER_HOME": name}):
            bridge = Bridge()
            self.addCleanup(bridge.stop)
            result = bridge.dispatch({"op": "networkSet", "route": {"mode": "direct"}})
            self.assertEqual(result["mode"], "direct")
            with self.assertRaises(ValueError):
                bridge.dispatch({"op": "networkSet", "route": {"mode": "manual", "server": "x:y@a:123"}})
            self.assertEqual(bridge.dispatch({"op": "networkGet"})["mode"], "direct")
            self.assertEqual(load_route(Path(name)), (route("direct"), False))

            hidden = "Cookie=secrets https://private.test/path"
            with patch.object(checks, "open_network", side_effect=URLError(TimeoutError(hidden))):
                report = checks.diagnose(route("manual", "127.0.0.1:1234"), threading.Event(),
                                         targets=(("images", "http://127.0.0.1:1/fixture"),))
            pretty = json.dumps(report)
            self.assertNotIn(hidden, pretty)
            self.assertNotIn("127.0.0.1", pretty)
            self.assertEqual(report["results"][0]["status"], "timeout")
            self.assertEqual(bridge.dispatch({"op": "networkGet"})["mode"], "direct")

    def test_edge_launch_modes_are_app_scoped_and_reset(self):
        with patch.object(edge_session, "edge_executable", return_value=Path("Edge")):
            with using_route(route("direct")):
                self.assertIn("--no-proxy-server", edge_session._edge_args(Path("profile")))
            with using_route(route("manual", "127.0.0.1:1234")):
                self.assertIn("--proxy-server=http://127.0.0.1:1234", edge_session._edge_args(Path("profile")))
            self.assertEqual(active_route().mode, "system")
            self.assertFalse(any("proxy" in arg for arg in edge_session._edge_args(Path("profile"))))

    def test_windows_edge_direct_manual_and_bad_proxy_use_only_loopback(self):
        if os.name != "nt" or os.environ.get("PIXURE_TEST_EDGE_LOOPBACK") != "1":
            self.skipTest("requires opt-in local Windows Edge fixture")
        edge_args = edge_session._edge_args

        def synthetic_args(profile):
            # Test process only: a synthetic hostname may be served by our
            # loopback proxy, but must never be externally resolved.
            return [*edge_args(profile), "--disable-background-networking", "--disable-sync",
                    "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1"]

        def navigate(target, config):
            name = Path(mkdtemp(prefix="pixure-edge-test-"))
            try:
                with using_route(config), edge_session.open_tab(name) as browser:
                    result = browser.call("Page.navigate", url=target)
                    if result.get("errorText"):
                        return result["errorText"]
                    limit = time.monotonic() + 4
                    while time.monotonic() < limit:
                        if browser.evaluate("document.body?.innerText") == "Pixure local fixture":
                            return None
                        time.sleep(.08)
                    return "fixture did not load"
            finally:
                # A shutdown Edge child can finish writing its GPU cache
                # shortly after the browser parent has already exited.
                for attempt in range(15):
                    try:
                        shutil.rmtree(name)
                        break
                    except OSError:
                        if not name.exists():
                            break
                        if attempt == 14:
                            raise
                        time.sleep(.15)

        with patch.object(edge_session, "_edge_args", side_effect=synthetic_args):
            with service() as (origin, direct), service() as (local_proxy, forwarded), socket.socket() as refused:
                target = "http://pixure-fixture.invalid/check"
                self.assertIsNone(navigate(origin + "/direct", route("direct")))
                self.assertIn(("GET", "/direct", None), direct)
                self.assertIsNone(navigate(target, route("manual", local_proxy)))
                self.assertEqual([r for r in forwarded if r[1] == target], [("GET", target, None)])
                refused.bind(("127.0.0.1", 0))
                bad = f"127.0.0.1:{refused.getsockname()[1]}"
                self.assertIn("ERR_PROXY", navigate(target, route("manual", bad)))
