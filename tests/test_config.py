import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from omarchy_calendar_sync import config

CALENDARS = [
    {"id": "a@example.com", "name": "Personal", "color": "#f83a22"},
    {"id": "b@example.com", "name": "Phases of the Moon", "color": "#fad165"},
    {"id": "c@example.com", "name": "Destify", "color": "#ffad46"},
]


class TestLoad(unittest.TestCase):
    def test_missing_file_returns_defaults(self):
        loaded = config.load(Path("/nonexistent/calendar-sync.json"))
        self.assertEqual(loaded, config.DEFAULTS)

    def test_partial_file_is_filled_with_defaults(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"window": {"futureDays": 90}}))
            loaded = config.load(path)
            self.assertEqual(loaded["window"]["futureDays"], 90)
            self.assertEqual(
                loaded["window"]["pastDays"], config.DEFAULTS["window"]["pastDays"]
            )
            self.assertEqual(loaded["calendars"], config.DEFAULTS["calendars"])

    def test_malformed_json_raises(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text("{not json")
            with self.assertRaises(config.ConfigError):
                config.load(path)

    def test_defaults_are_not_mutated_by_a_returned_config(self):
        loaded = config.load(Path("/nonexistent/calendar-sync.json"))
        loaded["calendars"]["include"].append("leaked@example.com")
        self.assertEqual(config.DEFAULTS["calendars"]["include"], [])

    def test_null_calendars_and_window_keys_fill_with_defaults(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"calendars": None, "window": None}))
            loaded = config.load(path)
            self.assertEqual(loaded["calendars"], config.DEFAULTS["calendars"])
            self.assertEqual(loaded["window"], config.DEFAULTS["window"])

    def test_null_past_days_raises_config_error_naming_the_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"window": {"pastDays": None}}))
            with self.assertRaises(config.ConfigError) as ctx:
                config.load(path)
            self.assertIn("pastDays", str(ctx.exception))

    def test_non_numeric_future_days_raises_config_error_naming_the_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"window": {"futureDays": "soon"}}))
            with self.assertRaises(config.ConfigError) as ctx:
                config.load(path)
            self.assertIn("futureDays", str(ctx.exception))

    def test_include_as_a_string_raises_config_error_naming_the_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"calendars": {"include": "Personal"}}))
            with self.assertRaises(config.ConfigError) as ctx:
                config.load(path)
            self.assertIn("include", str(ctx.exception))

    def test_calendars_as_a_list_raises_config_error_naming_the_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"calendars": ["Work"]}))
            with self.assertRaises(config.ConfigError) as ctx:
                config.load(path)
            self.assertIn("calendars must be an object", str(ctx.exception))


class TestEventsExclude(unittest.TestCase):
    ROWS = [
        {"title": "Chemistry - 2"},
        {"title": "Lab Helpers - 4"},
        {"title": "Lunch duty"},
        {"title": ""},
    ]

    def test_off_by_default(self):
        self.assertEqual(config.DEFAULTS["events"], {"exclude": []})
        self.assertEqual(config.drop_excluded_events(self.ROWS, config.DEFAULTS), self.ROWS)

    def test_title_containing_the_text_is_left_out(self):
        cfg = {"events": {"exclude": ["Lab Helpers"]}}
        titles = [r["title"] for r in config.drop_excluded_events(self.ROWS, cfg)]
        self.assertEqual(titles, ["Chemistry - 2", "Lunch duty", ""])

    def test_case_spacing_and_curly_apostrophes_do_not_matter(self):
        cfg = {"events": {"exclude": ["lab   HELPERS"]}}
        titles = [r["title"] for r in config.drop_excluded_events(self.ROWS, cfg)]
        self.assertNotIn("Lab Helpers - 4", titles)
        rows = [{"title": "Chef\u2019s Table"}, {"title": "Chefs"}]
        cfg = {"events": {"exclude": ["chef's table"]}}
        self.assertEqual(config.drop_excluded_events(rows, cfg), [{"title": "Chefs"}])

    def test_blank_text_hides_nothing(self):
        cfg = {"events": {"exclude": ["", "   "]}}
        self.assertEqual(config.drop_excluded_events(self.ROWS, cfg), self.ROWS)

    def test_a_string_instead_of_a_list_raises_config_error_naming_the_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"events": {"exclude": "Lunch duty"}}))
            with self.assertRaises(config.ConfigError) as ctx:
                config.load(path)
            self.assertIn("events.exclude", str(ctx.exception))

    def test_events_as_a_list_or_a_string_raises_config_error_naming_the_key(self):
        for events in (["Lab Helpers"], "Lab"):
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "c.json"
                path.write_text(json.dumps({"events": events}))
                with self.assertRaises(config.ConfigError) as ctx:
                    config.load(path)
                self.assertIn("events must be an object", str(ctx.exception))

    def test_loaded_from_the_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"events": {"exclude": ["Lunch duty"]}}))
            self.assertEqual(config.load(path)["events"]["exclude"], ["Lunch duty"])


class TestSelectCalendars(unittest.TestCase):
    def test_empty_include_selects_all(self):
        selected = config.select_calendars(CALENDARS, config.DEFAULTS)
        self.assertEqual(len(selected), 3)

    def test_include_by_name(self):
        cfg = {"calendars": {"include": ["Personal"], "exclude": []}}
        selected = config.select_calendars(CALENDARS, cfg)
        self.assertEqual([c["name"] for c in selected], ["Personal"])

    def test_include_by_id(self):
        cfg = {"calendars": {"include": ["c@example.com"], "exclude": []}}
        selected = config.select_calendars(CALENDARS, cfg)
        self.assertEqual([c["name"] for c in selected], ["Destify"])

    def test_exclude_removes_from_all(self):
        cfg = {"calendars": {"include": [], "exclude": ["Phases of the Moon"]}}
        selected = config.select_calendars(CALENDARS, cfg)
        self.assertEqual([c["name"] for c in selected], ["Personal", "Destify"])

    def test_exclude_beats_include(self):
        cfg = {"calendars": {"include": ["Personal"], "exclude": ["Personal"]}}
        self.assertEqual(config.select_calendars(CALENDARS, cfg), [])

    def test_unknown_name_selects_nothing_rather_than_everything(self):
        cfg = {"calendars": {"include": ["Typo"], "exclude": []}}
        self.assertEqual(config.select_calendars(CALENDARS, cfg), [])


class TestWindowBounds(unittest.TestCase):
    def test_bounds_bracket_now(self):
        now = datetime(2026, 8, 10, 12, 0, tzinfo=timezone.utc)
        time_min, time_max = config.window_bounds(config.DEFAULTS, now)
        self.assertTrue(time_min.startswith("2026-08-03"))
        self.assertTrue(time_max.startswith("2026-10-09"))

    def test_bounds_respect_custom_window(self):
        now = datetime(2026, 8, 10, 12, 0, tzinfo=timezone.utc)
        cfg = {"window": {"pastDays": 1, "futureDays": 2}}
        time_min, time_max = config.window_bounds(cfg, now)
        self.assertTrue(time_min.startswith("2026-08-09"))
        self.assertTrue(time_max.startswith("2026-08-12"))


class TestGwsPath(unittest.TestCase):
    def test_defaults_to_the_bare_name(self):
        self.assertEqual(config.DEFAULTS["gwsPath"], "gws")

    def test_an_absolute_path_is_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"gwsPath": "/opt/bin/gws"}))
            self.assertEqual(config.load(path)["gwsPath"], "/opt/bin/gws")


if __name__ == "__main__":
    unittest.main()
