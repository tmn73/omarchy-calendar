"""Tests for the iCal feed backend."""

import base64
import contextlib
import io
import time
import unittest
from datetime import datetime, timezone
from unittest import mock
from zoneinfo import ZoneInfo

from omarchy_calendar_sync import cli, config, ics, normalize

SAO_PAULO = ZoneInfo("America/Sao_Paulo")
URL = "https://calendar.google.com/calendar/ical/me%40example.com/private-abc123/basic.ics"

FEED = b"""BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Google Inc//Google Calendar 70.9054//EN
X-WR-CALNAME:me@example.com
X-WR-TIMEZONE:America/Sao_Paulo
BEGIN:VEVENT
UID:standup@google.com
DTSTART;TZID=America/Sao_Paulo:20261001T090000
DTEND;TZID=America/Sao_Paulo:20261001T091500
RRULE:FREQ=DAILY;COUNT=5
SUMMARY:Standup
X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij
ATTENDEE;PARTSTAT=ACCEPTED:mailto:me@example.com
BEGIN:VALARM
ACTION:DISPLAY
DESCRIPTION:This is an event reminder
TRIGGER:-PT10M
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:standup@google.com
RECURRENCE-ID;TZID=America/Sao_Paulo:20261003T090000
DTSTART;TZID=America/Sao_Paulo:20261003T090000
DTEND;TZID=America/Sao_Paulo:20261003T091500
SUMMARY:Standup
STATUS:CANCELLED
END:VEVENT
BEGIN:VEVENT
UID:trip@google.com
DTSTART;VALUE=DATE:20261010
DTEND;VALUE=DATE:20261013
SUMMARY:Trip
BEGIN:VALARM
ACTION:DISPLAY
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:dentist@google.com
DTSTART:20261005T170000Z
DTEND:20261005T180000Z
SUMMARY:Dentist
LOCATION:Rua A
DESCRIPTION:Bring the <b>x-ray</b><br>Parking &amp; entrance on Rua B
ATTENDEE;PARTSTAT=DECLINED:mailto:me@example.com
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER:-PT30M
END:VALARM
BEGIN:VALARM
ACTION:AUDIO
TRIGGER;RELATED=START:-P1D
END:VALARM
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER:-PT30M
END:VALARM
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER:PT0S
END:VALARM
BEGIN:VALARM
ACTION:EMAIL
SUMMARY:Reminder
DESCRIPTION:Reminder
ATTENDEE:mailto:me@example.com
TRIGGER:-PT2H
END:VALARM
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER;RELATED=END:-PT5M
END:VALARM
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER;VALUE=DATE-TIME:20261005T160000Z
END:VALARM
BEGIN:VALARM
ACTION:DISPLAY
TRIGGER:PT15M
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:imported-42@example.org
DTSTART:20261007T170000Z
DTEND:20261007T180000Z
SUMMARY:Imported
END:VEVENT
BEGIN:VEVENT
UID:floating@google.com
DTSTART:20261006T100000
DURATION:PT30M
SUMMARY:Floating
END:VEVENT
BEGIN:VEVENT
UID:old@google.com
DTSTART:20250101T100000Z
DTEND:20250101T110000Z
SUMMARY:Too old
END:VEVENT
END:VCALENDAR
"""

NOW = datetime(2026, 10, 3, 12, 0, tzinfo=timezone.utc)


def client(fetch=None, feeds=None, identity="me@example.com"):
    return ics.Ics(
        feeds if feeds is not None else [URL],
        identity=identity,
        fetch=fetch or (lambda url: FEED),
        local_tz=SAO_PAULO,
    )


def sync_rows(c):
    c.check()
    calendars = c.calendars()
    cfg = dict(config.DEFAULTS)
    lo, hi = config.window_bounds(cfg, NOW)
    rows = []
    for cal in calendars:
        rows.extend(normalize.normalize_all(c.events(cal["id"], lo, hi), cal, SAO_PAULO))
    return calendars, rows


OUTLOOK_FEED = b"""BEGIN:VCALENDAR\r
VERSION:2.0\r
PRODID:Microsoft Exchange Server 2010\r
X-WR-CALNAME:Work\r
BEGIN:VTIMEZONE\r
TZID:Romance Standard Time\r
BEGIN:STANDARD\r
DTSTART:16010101T030000\r
TZOFFSETFROM:+0200\r
TZOFFSETTO:+0100\r
RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10\r
END:STANDARD\r
BEGIN:DAYLIGHT\r
DTSTART:16010101T020000\r
TZOFFSETFROM:+0100\r
TZOFFSETTO:+0200\r
RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3\r
END:DAYLIGHT\r
END:VTIMEZONE\r
BEGIN:VTIMEZONE\r
TZID:Customized Time Zone\r
BEGIN:STANDARD\r
DTSTART:16010101T000000\r
TZOFFSETFROM:+0300\r
TZOFFSETTO:+0300\r
END:STANDARD\r
END:VTIMEZONE\r
BEGIN:VEVENT\r
UID:weekly@outlook\r
DTSTART;TZID=Romance Standard Time:20260921T100000\r
DTEND;TZID=Romance Standard Time:20260921T103000\r
RRULE:FREQ=WEEKLY;BYDAY=MO\r
SUMMARY:Weekly\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:custom@outlook\r
DTSTART;TZID="Customized Time Zone":20261002T120000\r
DTEND;TZID="Customized Time Zone":20261002T130000\r
SUMMARY:Custom\r
END:VEVENT\r
END:VCALENDAR\r
"""


class TestWindowsTimezones(unittest.TestCase):
    def test_windows_ids_become_iana_and_their_vtimezone_is_dropped(self):
        text = ics._windows_tzids_to_iana(OUTLOOK_FEED).decode()
        self.assertNotIn("Romance Standard Time", text)
        self.assertIn("DTSTART;TZID=Europe/Paris:20260921T100000", text)
        # An id with no IANA equivalent keeps its definition.
        self.assertIn("TZID:Customized Time Zone", text)
        self.assertIn('TZID="Customized Time Zone"', text)

    def test_a_feed_without_windows_ids_is_untouched(self):
        self.assertIs(ics._windows_tzids_to_iana(FEED), FEED)

    def test_a_folded_tzid_line_is_still_mapped(self):
        feed = (b"BEGIN:VCALENDAR\r\nBEGIN:VTIMEZONE\r\nTZID:Romance Standard\r\n  Time\r\n"
                b"END:VTIMEZONE\r\nBEGIN:VEVENT\r\nDTSTART;TZID=Romance Standard Time:20260921T100000\r\n"
                b"END:VEVENT\r\nEND:VCALENDAR\r\n")
        text = ics._windows_tzids_to_iana(feed).decode()
        self.assertNotIn("VTIMEZONE", text)
        self.assertIn("DTSTART;TZID=Europe/Paris:20260921T100000", text)

    def test_unterminated_timezone_blocks_cost_linear_time(self):
        # One mappable zone makes the rewrite run; the rest is a pile of
        # blocks that never end. A lazy regex rescanned the whole text for
        # each of them and took minutes on this size.
        head = (b"BEGIN:VCALENDAR\r\nBEGIN:VTIMEZONE\r\nTZID:Romance Standard Time\r\n"
                b"END:VTIMEZONE\r\n")
        body = head + b"BEGIN:VTIMEZONE\r\n" * 20000
        started = time.monotonic()
        ics._windows_tzids_to_iana(body)
        self.assertLess(time.monotonic() - started, 2)

    def test_outlook_times_land_across_the_dst_change(self):
        _calendars, rows = sync_rows(client(fetch=lambda url: OUTLOOK_FEED))
        weekly = {r["dateKey"]: r for r in rows if r["title"] == "Weekly"}
        # 10:00 Paris is 05:00 in Sao Paulo in summer time, 06:00 after 25 Oct.
        self.assertEqual(weekly["2026-10-19"]["start"], "2026-10-19T05:00:00-03:00")
        self.assertEqual(weekly["2026-10-26"]["start"], "2026-10-26T06:00:00-03:00")
        custom = [r for r in rows if r["title"] == "Custom"]
        self.assertEqual(custom[0]["start"], "2026-10-02T06:00:00-03:00")


class TestFeeds(unittest.TestCase):
    def test_config_shapes(self):
        self.assertEqual(ics.parse_feeds(URL)[0]["url"], URL)
        self.assertEqual(
            ics.parse_feeds([{"url": "webcal://x.example/a.ics", "name": "N"}]),
            [{"url": "https://x.example/a.ics", "name": "N", "color": ""}],
        )
        self.assertEqual(ics.parse_feeds([None, "", {"name": "no url"}]), [])

    def test_the_secret_url_never_reaches_ids_or_names(self):
        self.assertNotIn("private", ics.feed_id(URL))
        self.assertEqual(ics.redact(URL), "https://calendar.google.com/...")

    def test_a_secret_in_the_query_or_the_userinfo_stays_out_of_the_log(self):
        # A feed whose token is the whole URL, with no path to cut at.
        self.assertEqual(ics.redact("https://feeds.example.com?token=SECRET"),
                         "https://feeds.example.com/...")
        # Basic auth in the URL.
        self.assertEqual(ics.redact("https://me:hunter2@feeds.example.com/a.ics"),
                         "https://feeds.example.com/...")
        self.assertEqual(ics.redact("webcal://me:hunter2@feeds.example.com/a.ics"),
                         "https://feeds.example.com/...")

    def test_redact_keeps_the_port_and_never_raises(self):
        self.assertEqual(ics.redact("https://nas.example:5232/a.ics"), "https://nas.example:5232/...")
        self.assertEqual(ics.redact("https://[::1]:5232/a.ics"), "https://[::1]:5232/...")
        for url in ("https://[bad/a.ics", "https://me:p[w@feeds.example.com/a.ics",
                    "https://feeds.example.com:hunter2/a.ics"):
            self.assertEqual(ics.redact(url), "(malformed url)")
        self.assertEqual(ics.redact(""), "(no url)")

    def test_public_and_embed_links_are_named_as_the_wrong_address(self):
        self.assertEqual(ics.url_problem(URL), "")
        self.assertEqual(ics.url_problem("webcal://x.example/a.ics"), "")
        public = "https://calendar.google.com/calendar/ical/me%40example.com/public/basic.ics"
        embed = "https://calendar.google.com/calendar/embed?src=abc%40group.calendar.google.com"
        self.assertIn("public address", ics.url_problem(public))
        self.assertIn("embed link", ics.url_problem(embed))
        self.assertIn("https://", ics.url_problem("not a url"))

    def test_plain_http_is_refused_except_to_this_machine(self):
        self.assertIn("https://", ics.url_problem("http://cal.example/private-abc/basic.ics"))
        self.assertEqual(ics.url_problem("http://localhost:5232/me/cal.ics"), "")
        with self.assertRaisesRegex(ValueError, "in clear"):
            ics._http_get("http://cal.example/private-abc/basic.ics")

    def test_no_feeds_is_an_error(self):
        with self.assertRaises(ics.IcsError):
            client(feeds=[]).check()


class TestExpansion(unittest.TestCase):
    def setUp(self):
        self.calendars, self.rows = sync_rows(client())
        self.by_title = {}
        for row in self.rows:
            self.by_title.setdefault(row["title"], []).append(row)

    def test_calendar_name_comes_from_the_feed(self):
        self.assertEqual(self.calendars[0]["name"], "me@example.com")
        self.assertEqual(self.calendars[0]["color"], ics.FEED_COLORS[0])

    def test_feeds_without_a_colour_get_distinct_ones(self):
        other = "https://calendar.google.com/calendar/ical/b%40example.com/private-x/basic.ics"
        calendars = client(feeds=[URL, other]).calendars()
        self.assertEqual([c["color"] for c in calendars], list(ics.FEED_COLORS[:2]))

    def test_recurrence_is_expanded_and_cancelled_instance_dropped(self):
        days = [row["dateKey"] for row in self.by_title["Standup"]]
        self.assertEqual(days, ["2026-10-01", "2026-10-02", "2026-10-04", "2026-10-05"])
        self.assertEqual(len({row["id"] for row in self.by_title["Standup"]}), 4)

    def test_meet_link_and_answer(self):
        standup = self.by_title["Standup"][0]
        self.assertEqual(standup["meetingUrl"], "https://meet.google.com/abc-defg-hij")
        self.assertEqual(standup["responseStatus"], "accepted")
        self.assertEqual(self.by_title["Dentist"][0]["responseStatus"], "declined")

    def test_all_day_spans_days_with_exclusive_end(self):
        trip = self.by_title["Trip"]
        self.assertTrue(trip[0]["allDay"])
        self.assertEqual([r["dateKey"] for r in trip], ["2026-10-10", "2026-10-11", "2026-10-12"])

    def test_utc_and_floating_times_land_in_local_time(self):
        self.assertEqual(self.by_title["Dentist"][0]["start"], "2026-10-05T14:00:00-03:00")
        floating = self.by_title["Floating"][0]
        self.assertEqual(floating["start"], "2026-10-06T10:00:00-03:00")
        self.assertEqual(floating["end"], "2026-10-06T10:30:00-03:00")

    def test_events_outside_the_window_are_skipped(self):
        self.assertNotIn("Too old", self.by_title)


class TestNewFields(unittest.TestCase):
    def setUp(self):
        _calendars, rows = sync_rows(client())
        self.by_title = {}
        for row in rows:
            self.by_title.setdefault(row["title"], []).append(row)

    def test_display_and_audio_alarms_before_the_start_become_reminders(self):
        # Email, end-relative, absolute and after-start alarms are left out.
        self.assertEqual(self.by_title["Dentist"][0]["reminders"], [0, 30, 1440])

    def test_every_occurrence_of_a_series_keeps_its_alarm(self):
        self.assertEqual({tuple(r["reminders"]) for r in self.by_title["Standup"]}, {(10,)})

    def test_an_alarm_without_a_trigger_is_no_reminder(self):
        self.assertEqual(self.by_title["Trip"][0]["reminders"], [])

    def test_description_is_plain_text(self):
        self.assertEqual(self.by_title["Dentist"][0]["description"],
                         "Bring the x-ray\nParking & entrance on Rua B")

    def test_google_events_link_to_google_calendar(self):
        eid = base64.urlsafe_b64encode(b"dentist me@example.com").decode().rstrip("=")
        self.assertEqual(self.by_title["Dentist"][0]["eventUrl"],
                         "https://calendar.google.com/calendar/event?eid=" + eid)

    def test_occurrences_link_to_their_series(self):
        eid = base64.urlsafe_b64encode(b"standup me@example.com").decode().rstrip("=")
        self.assertEqual({r["eventUrl"] for r in self.by_title["Standup"]},
                         {"https://calendar.google.com/calendar/event?eid=" + eid})

    def test_an_imported_uid_gets_no_link(self):
        self.assertEqual(self.by_title["Imported"][0]["eventUrl"], "")

    def test_a_feed_from_elsewhere_gets_no_links(self):
        _calendars, rows = sync_rows(client(feeds=["https://cloud.example.com/remote.php/dav/me.ics"]))
        self.assertEqual({row["eventUrl"] for row in rows}, {""})


class TestGoogleLinks(unittest.TestCase):
    def test_calendar_id_comes_from_secret_and_public_paths(self):
        self.assertEqual(ics.google_calendar_id(URL), "me@example.com")
        group = "webcal://calendar.google.com/calendar/ical/abc%40group.calendar.google.com/public/basic.ics"
        self.assertEqual(ics.google_calendar_id(group), "abc@group.calendar.google.com")

    def test_other_hosts_and_paths_have_no_calendar_id(self):
        for url in (
            "https://evil.example/calendar/ical/me%40example.com/private-abc/basic.ics",
            "https://calendar.google.com/calendar/embed?src=me%40example.com",
            "https://calendar.google.com/calendar/ical/me%40example.com/private-abc/other.ics",
            "",
        ):
            self.assertEqual(ics.google_calendar_id(url), "", url)

    def test_event_url_is_unpadded_base64url_of_id_and_calendar(self):
        url = ics.google_event_url("abc123@google.com", "me@example.com")
        prefix, eid = url.split("eid=", 1)
        self.assertEqual(prefix, "https://calendar.google.com/calendar/event?")
        self.assertNotIn("=", eid)
        padded = eid + "=" * (-len(eid) % 4)
        self.assertEqual(base64.urlsafe_b64decode(padded), b"abc123 me@example.com")

    def test_no_link_without_a_google_uid_or_calendar(self):
        self.assertEqual(ics.google_event_url("abc@example.org", "me@example.com"), "")
        self.assertEqual(ics.google_event_url("abc@google.com", ""), "")


class TestFailures(unittest.TestCase):
    def test_one_broken_feed_does_not_sink_the_others(self):
        def fetch(url):
            if "broken" in url:
                raise OSError("boom")
            return FEED

        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            calendars = client(fetch=fetch, feeds=["https://broken.example/a.ics", URL]).calendars()
        self.assertEqual(len(calendars), 1)
        self.assertIn("skipping https://broken.example/...: boom", stdout.getvalue())

    def test_every_feed_failing_is_a_sync_error_that_hides_the_secret_path(self):
        def fetch(url):
            raise OSError("boom")

        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ics.IcsError) as caught:
            client(fetch=fetch).calendars()
        self.assertNotIn("private", str(caught.exception))


class TestMalformedAddresses(unittest.TestCase):
    """Through calendars() and the real _http_get: the printed line is what
    reaches the journal. Each address is refused before any connection."""

    ADDRESSES = (
        "https://me:hunter2@feeds.example.com/a.ics",
        "https://me:hunter2[@feeds.example.com/a.ics",
        "https://me:hunter2\u2100@feeds.example.com/a.ics",
        "https://me:hunter2@feeds.example.com:443/a.ics",
        "https://me:x@hunter2/word@feeds.example.com/a.ics",
        "https://feeds.example.com/private-hunter2 x/a.ics",
        "http://me:hunter2[@feeds.example.com/a.ics",
    )

    def test_a_malformed_feed_is_skipped_and_its_secret_stays_out_of_the_log(self):
        good = "https://good.example/a.ics"
        body = b"BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:x\r\nX-WR-CALNAME:Good\r\nEND:VCALENDAR\r\n"
        for address in self.ADDRESSES:
            with self.subTest(address):
                source = ics.Ics([address, good],
                                 fetch=lambda url: body if url == good else ics._http_get(url))
                stdout = io.StringIO()
                with contextlib.redirect_stdout(stdout), \
                        mock.patch("socket.getaddrinfo", side_effect=AssertionError("asked DNS")):
                    found = source.calendars()
                self.assertEqual([calendar["name"] for calendar in found], ["Good"])
                self.assertIn("skipping", stdout.getvalue())
                self.assertNotIn("hunter2", stdout.getvalue())

                with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ics.IcsError) as caught:
                    ics.Ics([address]).calendars()
                self.assertNotIn("hunter2", str(caught.exception))


class TestBackendSelection(unittest.TestCase):
    def test_ics_backend_is_selectable(self):
        cfg = dict(config.DEFAULTS, backend="ics", ics=[URL])
        built = cli.build_client(cfg)
        self.assertEqual(built.SOURCE_NAME, "ics")
        self.assertFalse(built.can_write)


if __name__ == "__main__":
    unittest.main()
