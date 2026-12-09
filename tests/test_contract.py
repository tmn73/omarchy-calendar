import json
import unittest
from pathlib import Path

from omarchy_calendar_sync import contract

FIXTURES = Path(__file__).parent / "fixtures"


class TestValidate(unittest.TestCase):
    def load(self):
        return json.loads((FIXTURES / "calendar-events.json").read_text())

    def test_fixture_is_valid(self):
        self.assertEqual(contract.validate(self.load()), [])

    def test_wrong_version_is_reported(self):
        doc = self.load()
        doc["version"] = 2
        self.assertIn("version", " ".join(contract.validate(doc)))

    def test_missing_events_key_is_reported(self):
        doc = self.load()
        del doc["events"]
        self.assertTrue(contract.validate(doc))

    def test_event_missing_field_is_reported(self):
        doc = self.load()
        del doc["events"][0]["dateKey"]
        problems = contract.validate(doc)
        self.assertTrue(any("dateKey" in p for p in problems))

    def test_bad_datekey_shape_is_reported(self):
        doc = self.load()
        doc["events"][0]["dateKey"] = "10/08/2026"
        problems = contract.validate(doc)
        self.assertTrue(any("dateKey" in p for p in problems))

    def test_allday_must_be_boolean(self):
        doc = self.load()
        doc["events"][0]["allDay"] = "yes"
        problems = contract.validate(doc)
        self.assertTrue(any("allDay" in p for p in problems))

    def test_unknown_fields_are_tolerated(self):
        doc = self.load()
        doc["events"][0]["futureField"] = "whatever"
        self.assertEqual(contract.validate(doc), [])


class TestBuildDocument(unittest.TestCase):
    def test_builds_a_valid_document(self):
        doc = contract.build_document([], "2026-08-10T16:42:00+00:00", "gws/0.13.2")
        self.assertEqual(contract.validate(doc), [])
        self.assertEqual(doc["version"], contract.CONTRACT_VERSION)


class TestOptionalFields(unittest.TestCase):
    def load(self):
        return json.loads((FIXTURES / "calendar-events.json").read_text())

    def test_a_document_without_the_optional_fields_is_still_valid(self):
        # Third-party writers predate these fields. Upgrading must not break them.
        doc = self.load()
        for event in doc["events"]:
            for field in contract.OPTIONAL_EVENT_FIELDS:
                event.pop(field, None)
        self.assertEqual(contract.validate(doc), [])

    def test_optional_fields_are_type_checked_when_present(self):
        doc = self.load()
        doc["events"][0]["eventType"] = 42
        problems = contract.validate(doc)
        self.assertTrue(any("eventType" in p for p in problems))

    def test_a_non_https_meeting_url_is_rejected(self):
        doc = self.load()
        doc["events"][0]["meetingUrl"] = "javascript:alert(1)"
        problems = contract.validate(doc)
        self.assertTrue(any("meetingUrl" in p for p in problems))

    def test_an_empty_meeting_url_is_accepted(self):
        doc = self.load()
        doc["events"][0]["meetingUrl"] = ""
        self.assertEqual(contract.validate(doc), [])

    def test_writable_calendars_is_optional(self):
        doc = self.load()
        self.assertNotIn("writableCalendars", doc)
        self.assertEqual(contract.validate(doc), [])

    def test_writable_calendars_must_be_a_list_of_calendars(self):
        doc = self.load()
        doc["writableCalendars"] = [{"id": "me@example.com", "name": "Me", "color": "#7bd148"}]
        self.assertEqual(contract.validate(doc), [])
        doc["writableCalendars"] = [{"id": "me@example.com"}]
        self.assertTrue(any("writableCalendars[0].name" in p for p in contract.validate(doc)))
        doc["writableCalendars"] = "me@example.com"
        self.assertIn("writableCalendars must be a list", contract.validate(doc))

    def test_build_document_omits_an_empty_writable_list(self):
        doc = contract.build_document([], "2026-09-25T00:00:00+00:00", "gws/0.13.2", [])
        self.assertNotIn("writableCalendars", doc)
        writable = [{"id": "a@example.com", "name": "A", "color": "#000000"}]
        doc = contract.build_document([], "2026-09-25T00:00:00+00:00", "gws/0.13.2", writable)
        self.assertEqual(doc["writableCalendars"], writable)

    def test_guest_suggestions_is_optional_and_typed(self):
        doc = self.load()
        doc["guestSuggestions"] = [{"email": "ana@example.com", "name": "Ana"}]
        self.assertEqual(contract.validate(doc), [])
        doc["guestSuggestions"] = [{"name": "Ana"}]
        self.assertTrue(any("guestSuggestions[0].email" in p for p in contract.validate(doc)))
        doc["guestSuggestions"] = "ana@example.com"
        self.assertIn("guestSuggestions must be a list", contract.validate(doc))


class TestDescriptionAndReminders(unittest.TestCase):
    def load(self):
        return json.loads((FIXTURES / "calendar-events.json").read_text())

    def test_valid_values_pass(self):
        doc = self.load()
        doc["events"][0]["description"] = "Agenda\n1. Plan"
        doc["events"][0]["reminders"] = [0, 10, 1440]
        doc["events"][1]["reminders"] = []
        self.assertEqual(contract.validate(doc), [])

    def test_description_must_be_a_string(self):
        doc = self.load()
        doc["events"][0]["description"] = ["no"]
        self.assertTrue(any("description" in p for p in contract.validate(doc)))

    def test_reminders_must_be_non_negative_integers(self):
        for bad in ("10", [10, -1], [1.5], [True], [None], {"minutes": 10}):
            doc = self.load()
            doc["events"][0]["reminders"] = bad
            self.assertTrue(any("reminders" in p for p in contract.validate(doc)), bad)


class TestHttpsUrl(unittest.TestCase):
    def test_matches_the_widgets_rule(self):
        self.assertTrue(contract.is_https_url("https://meet.google.com/abc-defg-hij"))
        for bad in ("http://x.example", "https://x.example/a b", "https://x.example/\u00a0",
                    "https://x.example/\"", "https://x.example/<", "", None, 5):
            self.assertFalse(contract.is_https_url(bad), bad)


if __name__ == "__main__":
    unittest.main()


class TestDocumentSize(unittest.TestCase):
    def test_a_document_past_the_size_cap_is_refused(self):
        from unittest import mock
        row = {
            "id": "e1", "calendarId": "c", "calendarName": "C", "color": "#123456",
            "dateKey": "2026-08-10", "start": "2026-08-10T09:00:00-05:00",
            "end": "2026-08-10T10:00:00-05:00", "allDay": False, "title": "t" * 400,
            "location": "", "meetingUrl": "",
        }
        doc = contract.build_document([dict(row) for _ in range(50)], "2026-08-10T00:00:00+00:00", "gws/0.13.2")
        self.assertEqual(contract.validate(doc), [])
        with mock.patch.object(contract, "MAX_DOCUMENT_BYTES", 10_000):
            self.assertEqual(len(contract.validate(doc)), 1)
            self.assertIn("more than", contract.validate(doc)[0])
