"""Tests for the limits on what one sync may hold and how long it may run."""

import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

from omarchy_calendar_sync import budget, cli, config, gws, ics
from tests.test_cli import BOGOTA, NOW, FakeGws, run_quietly

START = datetime(2026, 8, 1, tzinfo=timezone.utc)
END = datetime(2026, 10, 1, tzinfo=timezone.utc)


def _calendar(rule):
    icalendar, _rie = ics._load_libs()
    return icalendar.Calendar.from_ical(
        "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:test\r\nBEGIN:VEVENT\r\nUID:x\r\n"
        "DTSTART:20260801T090000Z\r\nDTEND:20260801T091500Z\r\n"
        "RRULE:%s\r\nSUMMARY:x\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n" % rule
    )


def _event(n):
    return {
        "id": "evt%d" % n,
        "status": "confirmed",
        "summary": "Event %d" % n,
        "start": {"dateTime": "2026-08-10T09:00:00-05:00"},
        "end": {"dateTime": "2026-08-10T09:15:00-05:00"},
    }


class OccurrencesTest(unittest.TestCase):
    def test_a_rule_that_repeats_every_second_stops_at_the_limit(self):
        _icalendar, rie = ics._load_libs()
        began = time.monotonic()
        with self.assertRaises(budget.TooManyEvents):
            budget.occurrences(rie, _calendar("FREQ=SECONDLY"), START, END, limit=1000)
        self.assertLess(time.monotonic() - began, 5)

    def test_many_fast_series_in_one_resource_are_refused_before_any_expansion(self):
        icalendar, rie = ics._load_libs()
        series = "".join(
            "BEGIN:VEVENT\r\nUID:s%d\r\nDTSTART:20260801T090000Z\r\n"
            "RRULE:FREQ=SECONDLY\r\nEND:VEVENT\r\n" % n for n in range(50)
        )
        calendar = icalendar.Calendar.from_ical(
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:t\r\n%sEND:VCALENDAR\r\n" % series
        )
        expanded = mock.Mock(side_effect=AssertionError("expanded before the check"))
        with mock.patch.object(rie, "of", expanded), self.assertRaises(budget.TooManyEvents):
            budget.occurrences(rie, calendar, START, END)

    def test_by_parts_that_multiply_a_daily_rule_count_toward_the_ceiling(self):
        _icalendar, rie = ics._load_libs()
        rule = "FREQ=DAILY;BYHOUR=%s;BYMINUTE=%s" % (
            ",".join(map(str, range(24))), ",".join(map(str, range(60))))
        self.assertEqual(budget.ceiling(_calendar(rule), START, END), 1 + 24 * 60)

    def test_a_feeds_past_costs_nothing(self):
        icalendar, _rie = ics._load_libs()
        past = "".join(
            "BEGIN:VEVENT\r\nUID:p%d\r\nDTSTART:20200101T090000Z\r\n"
            "DTEND:20200101T100000Z\r\nEND:VEVENT\r\n" % n for n in range(30)
        )
        ended = ("BEGIN:VEVENT\r\nUID:e\r\nDTSTART:20200101T090000Z\r\n"
                 "RRULE:FREQ=HOURLY;UNTIL=20210101T000000Z\r\nEND:VEVENT\r\n")
        calendar = icalendar.Calendar.from_ical(
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:t\r\n%s%sEND:VCALENDAR\r\n" % (past, ended)
        )
        self.assertEqual(budget.ceiling(calendar, START, END), 0)

    def test_an_ordinary_rule_gives_what_between_gives(self):
        _icalendar, rie = ics._load_libs()
        calendar = _calendar("FREQ=DAILY")
        found = budget.occurrences(rie, calendar, START, END)
        expected = rie.of(calendar).between(START, END)
        self.assertEqual([c["DTSTART"].dt for c in found], [c["DTSTART"].dt for c in expected])
        self.assertEqual(len(found), 61)

    def _feed(self, body):
        icalendar, _rie = ics._load_libs()
        return icalendar.Calendar.from_ical(
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:t\r\n%sEND:VCALENDAR\r\n" % body
        )

    def test_a_feeds_past_never_reaches_the_recurrence_library(self):
        # The library asks every series about every slice of the window, so
        # a Google feed with years of history cost a minute of CPU per sync.
        _icalendar, rie = ics._load_libs()
        past = "".join(
            "BEGIN:VEVENT\r\nUID:p%d\r\nDTSTART:20200101T090000Z\r\n"
            "DTEND:20200101T100000Z\r\nEND:VEVENT\r\n" % n for n in range(3000)
        )
        ended = "".join(
            "BEGIN:VEVENT\r\nUID:e%d\r\nDTSTART:20200101T090000Z\r\n"
            "RRULE:FREQ=WEEKLY;UNTIL=20210101T000000Z\r\nEND:VEVENT\r\n" % n
            for n in range(300)
        )
        current = ("BEGIN:VEVENT\r\nUID:c\r\nDTSTART:20260801T090000Z\r\n"
                   "DTEND:20260801T091500Z\r\nRRULE:FREQ=DAILY\r\nEND:VEVENT\r\n")
        calendar = self._feed(past + ended + current)
        handed = []
        real_of = rie.of

        def spy(given, *args, **kwargs):
            handed.append(given)
            return real_of(given, *args, **kwargs)

        with mock.patch.object(rie, "of", spy):
            found = budget.occurrences(rie, calendar, START, END)
        self.assertEqual(len(found), 61)
        self.assertEqual([str(c["UID"]) for c in handed[0].walk("VEVENT")], ["c"])

    def test_pruning_keeps_what_the_window_can_show(self):
        _icalendar, rie = ics._load_libs()
        calendar = self._feed(
            # A series that ended, with one occurrence moved into the window.
            "BEGIN:VEVENT\r\nUID:s\r\nDTSTART:20260101T090000Z\r\n"
            "DTEND:20260101T100000Z\r\nRRULE:FREQ=WEEKLY;UNTIL=20260301T000000Z\r\n"
            "END:VEVENT\r\n"
            "BEGIN:VEVENT\r\nUID:s\r\nRECURRENCE-ID:20260108T090000Z\r\n"
            "DTSTART:20260810T090000Z\r\nDTEND:20260810T100000Z\r\nEND:VEVENT\r\n"
            # Began before the window, still running inside it.
            "BEGIN:VEVENT\r\nUID:long\r\nDTSTART:20260720T090000Z\r\n"
            "DURATION:P20D\r\nEND:VEVENT\r\n"
            "BEGIN:VEVENT\r\nUID:allday\r\nDTSTART;VALUE=DATE:20260731\r\n"
            "DTEND;VALUE=DATE:20260802\r\nEND:VEVENT\r\n"
            # Nowhere near the window.
            "BEGIN:VEVENT\r\nUID:old\r\nDTSTART:20200101T090000Z\r\n"
            "DTEND:20200101T100000Z\r\nEND:VEVENT\r\n"
        )
        found = budget.occurrences(rie, calendar, START, END)
        expected = rie.of(calendar).between(START, END)
        key = lambda c: (str(c["UID"]), str(c["DTSTART"].dt))
        self.assertEqual(sorted(map(key, found)), sorted(map(key, expected)))
        self.assertEqual(sorted(str(c["UID"]) for c in found), ["allday", "long", "s"])
        self.assertEqual(
            [str(c["UID"]) for c in budget.within(calendar, START, END).walk("VEVENT")],
            # The ended series and the old event go; the moved occurrence stays.
            ["s", "long", "allday"],
        )

    def test_a_series_ended_just_before_the_window_keeps_its_running_last_event(self):
        # 23:00 to 01:00 every night until 31 July: the last one is still
        # running when the window opens at midnight on 1 August.
        _icalendar, rie = ics._load_libs()
        calendar = self._feed(
            "BEGIN:VEVENT\r\nUID:night\r\nDTSTART:20260701T230000Z\r\n"
            "DTEND:20260702T010000Z\r\nRRULE:FREQ=DAILY;UNTIL=20260731T230000Z\r\n"
            "END:VEVENT\r\n"
        )
        found = budget.occurrences(rie, calendar, START, END)
        expected = rie.of(calendar).between(START, END)
        self.assertEqual([c["DTSTART"].dt for c in found], [c["DTSTART"].dt for c in expected])
        self.assertEqual(len(found), 1)


class SyncBudgetTest(unittest.TestCase):
    def sync(self, client):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "calendar-events.json"
            code = run_quietly(client, config.DEFAULTS, NOW, out, BOGOTA)
            return code, json.loads(out.read_text())

    def test_a_calendar_past_the_event_budget_is_skipped_and_the_rest_kept(self):
        calendars = [
            {"id": "mine", "name": "Mine", "color": "#f83a22", "primary": True},
            {"id": "flood", "name": "Flood", "color": "#16a765"},
        ]
        events = {"mine": [_event(0)], "flood": [_event(n) for n in range(1, 30)]}
        with mock.patch.object(budget, "MAX_EVENTS", 10):
            code, doc = self.sync(FakeGws(calendars=calendars, events=events))
        self.assertEqual(code, 0)
        self.assertEqual([row["title"] for row in doc["events"]], ["Event 0"])

    def test_a_calendar_past_the_byte_budget_is_skipped_and_the_rest_kept(self):
        calendars = [
            {"id": "mine", "name": "Mine", "color": "#f83a22", "primary": True},
            {"id": "flood", "name": "Flood", "color": "#16a765"},
        ]
        heavy = [dict(_event(n), summary="\U0001f600" * 400, description="\U0001f600" * 1500)
                 for n in range(1, 30)]
        events = {"mine": [_event(0)], "flood": heavy}
        with mock.patch.object(budget, "MAX_ROW_BYTES", 20_000):
            code, doc = self.sync(FakeGws(calendars=calendars, events=events))
        self.assertEqual(code, 0)
        self.assertEqual([row["title"] for row in doc["events"]], ["Event 0"])

    def test_a_calendar_whose_id_is_too_long_is_skipped_and_never_offered(self):
        calendars = [
            {"id": "mine", "name": "Mine", "color": "#f83a22", "primary": True, "writable": True},
            {"id": "x" * 2000, "name": "Long", "color": "#16a765", "writable": True},
        ]
        events = {"mine": [_event(0)], "x" * 2000: [_event(1)]}
        client = FakeGws(calendars=calendars, events=events)
        client.can_write = True
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "calendar-events.json"
            code = run_quietly(client, {**config.DEFAULTS, "write": True}, NOW, out, BOGOTA)
            doc = json.loads(out.read_text())
        self.assertEqual(code, 0)
        self.assertEqual([row["title"] for row in doc["events"]], ["Event 0"])
        self.assertEqual([c["id"] for c in doc["writableCalendars"]], ["mine"])

    def test_when_every_calendar_is_skipped_the_last_file_stays_and_the_sync_fails(self):
        calendars = [{"id": "flood", "name": "Flood", "color": "#16a765", "primary": True}]
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "calendar-events.json"
            out.write_text("last good file")
            with mock.patch.object(budget, "MAX_ROWS", 3), \
                    contextlib.redirect_stderr(io.StringIO()) as stderr:
                code = run_quietly(FakeGws(calendars=calendars, events=[_event(n) for n in range(10)]),
                                   config.DEFAULTS, NOW, out, BOGOTA)
            self.assertEqual(code, cli.EXIT_WILL_NOT_RECOVER)
            self.assertEqual(out.read_text(), "last good file")
        self.assertIn("every calendar was skipped", stderr.getvalue())
        self.assertNotIn("auth login", stderr.getvalue())

    def test_a_calendar_past_the_row_budget_is_skipped_and_the_rest_kept(self):
        calendars = [
            {"id": "mine", "name": "Mine", "color": "#f83a22", "primary": True},
            {"id": "flood", "name": "Flood", "color": "#16a765"},
        ]
        events = {"mine": [_event(0)], "flood": [_event(n) for n in range(1, 30)]}
        with mock.patch.object(budget, "MAX_ROWS", 10):
            code, doc = self.sync(FakeGws(calendars=calendars, events=events))
        self.assertEqual(code, 0)
        self.assertEqual([row["title"] for row in doc["events"]], ["Event 0"])


class MemoryCapTest(unittest.TestCase):
    def run_python(self, code):
        return subprocess.run(
            [sys.executable, "-c", code], capture_output=True, text=True, timeout=60,
            env=dict(os.environ, PYTHONPATH=str(Path(budget.__file__).parent.parent)),
        )

    def test_a_run_past_the_memory_cap_gets_a_memory_error(self):
        result = self.run_python(
            "from omarchy_calendar_sync import budget\n"
            "budget.cap_memory()\n"
            "try:\n    block = bytearray(budget.MAX_MEMORY_BYTES + 1)\n"
            "except MemoryError:\n    print('capped')\n"
        )
        self.assertEqual(result.stdout.strip(), "capped")

    def test_a_helper_gets_its_own_limits_back(self):
        result = self.run_python(
            "import resource, subprocess, sys\n"
            "from omarchy_calendar_sync import budget\n"
            "budget.cap_memory()\n"
            "child = 'import resource; s, h = resource.getrlimit(resource.RLIMIT_DATA); print(s == h)'\n"
            "print(subprocess.run([sys.executable, '-c', child], capture_output=True, text=True,"
            " preexec_fn=budget.uncap_memory).stdout.strip())\n"
        )
        self.assertEqual(result.stdout.strip(), "True")


class DeadlineTest(unittest.TestCase):
    def test_the_deadline_ends_a_wait_that_would_never_end(self):
        began = time.monotonic()
        with self.assertRaises(budget.TookTooLong):
            with budget.deadline(1):
                time.sleep(30)
        self.assertLess(time.monotonic() - began, 5)

    def test_a_sync_past_its_deadline_fails_and_keeps_the_old_file(self):
        class Hangs(FakeGws):
            def events(self, calendar_id, time_min, time_max):
                time.sleep(30)

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "calendar-events.json"
            out.write_text("old")
            with mock.patch.object(budget, "SYNC_SECONDS", 1), \
                    mock.patch.object(config, "load", return_value=dict(config.DEFAULTS)), \
                    mock.patch.object(cli, "build_client", return_value=Hangs()), \
                    mock.patch.object(budget, "cap_memory"), \
                    mock.patch("sys.stderr"):
                code = cli.main(["--out", str(out)])
            self.assertEqual(code, cli.EXIT_WILL_NOT_RECOVER)
            self.assertEqual(out.read_text(), "old")

    def test_a_helper_that_hangs_is_stopped(self):
        with mock.patch.object(budget, "HELPER_SECONDS", 1):
            with self.assertRaisesRegex(gws.GwsError, "did not answer"):
                gws.Gws("/nonexistent", binary="sleep")._run(["30"])


if __name__ == "__main__":
    unittest.main()
