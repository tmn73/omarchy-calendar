"""Redirects from a calendar server, against a real local server."""

import http.server
import threading
import unittest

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

    def test_a_remote_feed_cannot_redirect_to_this_machine_or_a_local_network(self):
        remote = "https://calendar.example/private/feed.ics"
        for location in ("https://127.0.0.1/x", "https://localhost:8080/x", "https://192.168.1.10/x",
                         "https://[::1]/x", "https://169.254.169.254/x", "http://localhost/x"):
            with self.subTest(location=location), self.assertRaises(ValueError):
                ics._redirect_target(remote, location)
        self.assertEqual(ics._redirect_target(remote, "/other.ics"), "https://calendar.example/other.ics")
        self.assertEqual(ics._redirect_target(remote, "https://cdn.example/feed.ics"), "https://cdn.example/feed.ics")

    def test_the_google_api_client_does_not_follow_a_redirect_with_its_token(self):
        status, _body = gws._https("GET", self.url + "/api", {"Authorization": "Bearer secret"}, None)
        self.assertEqual(status, 302)
        self.assertEqual(_Redirecting.seen, [("/api", "Bearer secret")])


if __name__ == "__main__":
    unittest.main()
