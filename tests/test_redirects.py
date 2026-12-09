"""Redirects from a calendar server, against a real local server."""

import http.server
import socket
import threading
import unittest
from unittest import mock

from omarchy_calendar_sync import gws, ics

REDIRECT_BODY_BYTES = 256 * 1024 * 1024


class _Redirecting(http.server.BaseHTTPRequestHandler):
    written = {}
    seen = []

    def do_GET(self):
        type(self).seen.append((self.path, self.headers.get("Authorization")))
        if self.path.startswith("/hop/"):
            left = int(self.path.rsplit("/", 1)[1])
            if left == 0:
                self._answer(200, b"BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")
                return
            self._redirect("/hop/%d" % (left - 1), body=True)
        elif self.path == "/loop":
            self._redirect("/loop")
        elif self.path == "/to-plain":
            self._redirect("http://calendar.example/feed.ics")
        elif self.path == "/to-space":
            self._redirect("/my feed.ics")
        elif self.path == "/to-accent":
            self._redirect("/caf\u00e9.ics".encode("utf-8").decode("latin-1"))
        elif self.path in ("/my%20feed.ics", "/caf%C3%A9.ics"):
            self._answer(200, b"BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")
        elif self.path == "/api":
            self._redirect("/elsewhere")
        else:
            self._answer(404, b"")

    def _answer(self, status, body):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _redirect(self, location, body=False):
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", str(REDIRECT_BODY_BYTES if body else 0))
        self.end_headers()
        if not body:
            return
        sent = 0
        try:
            while sent < REDIRECT_BODY_BYTES:
                self.wfile.write(b"x" * 1024 * 1024)
                sent += 1024 * 1024
        except (BrokenPipeError, ConnectionResetError):
            pass
        type(self).written[self.path] = sent

    def log_message(self, *args):
        pass


class RedirectTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Redirecting)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.url = "http://127.0.0.1:%d" % cls.server.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        _Redirecting.seen.clear()
        _Redirecting.written.clear()

    def test_a_feed_follows_a_few_redirects_without_reading_their_bodies(self):
        self.assertTrue(ics._http_get(self.url + "/hop/3").startswith(b"BEGIN:VCALENDAR"))
        self.assertEqual([path for path, _ in _Redirecting.seen], ["/hop/3", "/hop/2", "/hop/1", "/hop/0"])
        for path in ("/hop/3", "/hop/2", "/hop/1"):
            self.assertLess(_Redirecting.written.get(path, 0), REDIRECT_BODY_BYTES)

    def test_a_feed_that_keeps_redirecting_is_refused(self):
        with self.assertRaisesRegex(ValueError, "more than %d times" % ics.MAX_REDIRECTS):
            ics._http_get(self.url + "/loop")
        self.assertEqual(len(_Redirecting.seen), ics.MAX_REDIRECTS + 1)

    def test_a_feed_redirected_to_plain_http_is_refused(self):
        with self.assertRaisesRegex(ValueError, "not https"):
            ics._http_get(self.url + "/to-plain")

    def test_a_redirect_to_a_path_with_a_space_or_an_accent_is_followed(self):
        for path, reached in (("/to-space", "/my%20feed.ics"), ("/to-accent", "/caf%C3%A9.ics")):
            with self.subTest(path=path):
                _Redirecting.seen.clear()
                self.assertTrue(ics._http_get(self.url + path).startswith(b"BEGIN:VCALENDAR"))
                self.assertEqual(_Redirecting.seen[-1][0], reached)

    def test_a_redirect_must_stay_on_https(self):
        remote = "https://calendar.example/private/feed.ics"
        for location in ("http://localhost/x", "http://calendar.example/x", "ftp://calendar.example/x"):
            with self.subTest(location=location), self.assertRaisesRegex(ValueError, "not https"):
                ics._redirect_target(remote, location)
        self.assertEqual(ics._redirect_target(remote, "/other.ics"), "https://calendar.example/other.ics")

    def test_a_hop_that_may_not_go_local_never_connects_to_a_local_address(self):
        for host in ("127.0.0.1", "localhost", "localhost.", "::1", "192.168.1.10", "169.254.169.254",
                     "2130706433", "0x7f.0.0.1", "127.1", "100.64.0.1"):
            with self.subTest(host=host):
                connection = ics._CheckedHTTPSConnection(host, 443, allow_local=False, outcome={}, timeout=1)
                with mock.patch.object(ics.socket, "socket") as make_socket, \
                        self.assertRaises(ics.LocalAddressRefused):
                    connection.connect()
                make_socket.assert_not_called()

    def test_a_name_with_one_internet_and_one_local_address_uses_only_the_internet_one(self):
        def info(address):
            return (socket.AF_INET, socket.SOCK_STREAM, 6, "", (address, 443))
        mixed = [info("10.0.0.5"), info("93.184.216.34"), info("127.0.0.1")]
        for allow_local in (False, True):
            self.assertEqual([i[4][0] for i in ics._candidates(mixed, allow_local)], ["93.184.216.34"])
        local = [info("10.0.0.5")]
        self.assertEqual(ics._candidates(local, False), [])
        self.assertEqual(ics._candidates(local, True), local)

    def test_the_connection_uses_the_address_it_checked(self):
        # A resolver that would answer a local address the second time.
        answers = [[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))],
                   [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 443))]]
        connected = []

        class FakeSocket:
            def __init__(self, *args):
                pass

            def settimeout(self, value):
                pass

            def connect(self, address):
                connected.append(address)
                raise OSError("stopped by the test")

            def close(self):
                pass

        connection = ics._CheckedHTTPSConnection("rebind.example", 443, allow_local=False, outcome={}, timeout=1)
        with mock.patch.object(ics, "_addresses", side_effect=lambda host, port: answers.pop(0)), \
                mock.patch.object(ics.socket, "socket", FakeSocket), self.assertRaises(OSError):
            connection.connect()
        self.assertEqual(connected, [("93.184.216.34", 443)])
        self.assertEqual(len(answers), 1)

    def test_a_redirect_is_not_followed_through_a_proxy(self):
        with mock.patch.object(ics, "_behind_proxy", return_value=True), \
                self.assertRaisesRegex(ValueError, "proxy"):
            ics._http_get(self.url + "/hop/1")
        self.assertEqual([path for path, _ in _Redirecting.seen], ["/hop/1"])

    def test_a_direct_feed_that_redirects_to_a_proxied_host_sends_nothing_there(self):
        proxied = []

        def behind_proxy(url):
            proxied.append(url)
            return "/hop/0" in url

        with mock.patch.object(ics, "_behind_proxy", side_effect=behind_proxy), \
                mock.patch.object(ics, "NO_REDIRECT_OPENER") as through_proxy, \
                self.assertRaisesRegex(ValueError, "proxy"):
            through_proxy.open.side_effect = AssertionError("the redirected request went to the proxy")
            ics._http_get(self.url + "/hop/1")
        through_proxy.open.assert_not_called()
        self.assertEqual([path for path, _ in _Redirecting.seen], ["/hop/1"])

    def test_the_google_api_client_does_not_follow_a_redirect_with_its_token(self):
        status, _body = gws._https("GET", self.url + "/api", {"Authorization": "Bearer secret"}, None)
        self.assertEqual(status, 302)
        self.assertEqual(_Redirecting.seen, [("/api", "Bearer secret")])


if __name__ == "__main__":
    unittest.main()
