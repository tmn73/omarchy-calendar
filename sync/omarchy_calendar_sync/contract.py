"""The file contract between the sync and the widget.

This module is the single source of truth for the shape of
~/.local/state/omarchy/calendar-events.json. Both the writer and the tests
import it, so the schema can never drift between them.
"""

import json
import re
from pathlib import Path

CONTRACT_VERSION = 1
# The bar loads the whole file on every change. The sync skips a calendar
# that would pass budget.MAX_ROW_BYTES, so this is the last guard.
MAX_DOCUMENT_BYTES = 32 * 1024 * 1024
CONTRACT_PATH = Path.home() / ".local" / "state" / "omarchy" / "calendar-events.json"

EVENT_FIELDS = (
    "id",
    "calendarId",
    "calendarName",
    "color",
    "dateKey",
    "start",
    "end",
    "allDay",
    "title",
    "location",
)

# Deliberately optional. The README promises that anything able to write this
# file works, so khal, vdirsyncer and hand-rolled scripts are consumers of this
# schema. Making a new field required would break every one of them on upgrade.
# Validated for type when present, never demanded.
OPTIONAL_EVENT_FIELDS = (
    "meetingUrl",
    "googleAccount",
    "eventUrl",
    "eventType",
    "responseStatus",
    "description",
    "reminders",
)
_OPTIONAL_STRING_FIELDS = tuple(f for f in OPTIONAL_EVENT_FIELDS if f != "reminders")

_DATE_KEY = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_COLOR = re.compile(r"^#[0-9a-fA-F]{6}$")

# https only. Meeting links arrive from whoever sent the invitation, so the
# widget must never be handed a scheme it would be unwise to launch. Must
# match Model.safeUrl exactly: when the widget is stricter than the sync, a
# URL is written, then silently refused, and there is no button and no error.
_HTTPS_URL = re.compile(r"^https://[^\s\"'<>]+$")


def is_https_url(text):
    """True when `text` is a URL the widget will agree to launch."""
    return isinstance(text, str) and bool(_HTTPS_URL.match(text))


def build_document(events, synced_at, source, writable_calendars=None, guest_suggestions=None,
                   failed_accounts=None):
    """Assemble a contract document from already normalized event rows.

    writableCalendars is written only when the sync may write, so a file
    from a read-only setup or from another writer carries no such key.
    """
    doc = {
        "version": CONTRACT_VERSION,
        "syncedAt": synced_at,
        "source": source,
        "events": events,
    }
    if writable_calendars:
        doc["writableCalendars"] = writable_calendars
    if guest_suggestions:
        doc["guestSuggestions"] = guest_suggestions
    # Accounts the sync skipped, each {"email", "primary"}, so a revoked
    # sign-in shows in Settings instead of only in the journal.
    if failed_accounts:
        doc["failedAccounts"] = failed_accounts
    return doc


def validate(doc):
    """Return a list of human readable problems. An empty list means valid."""
    problems = []

    if not isinstance(doc, dict):
        return ["document is not an object"]

    if doc.get("version") != CONTRACT_VERSION:
        problems.append(
            f"version must be {CONTRACT_VERSION}, got {doc.get('version')!r}"
        )

    for key in ("syncedAt", "source"):
        if not isinstance(doc.get(key), str) or not doc.get(key):
            problems.append(f"{key} must be a non-empty string")

    events = doc.get("events")
    if not isinstance(events, list):
        problems.append("events must be a list")
        return problems

    if "writableCalendars" in doc:
        problems.extend(_validate_writable(doc["writableCalendars"]))
    if "guestSuggestions" in doc:
        problems.extend(_validate_suggestions(doc["guestSuggestions"]))
    if "failedAccounts" in doc:
        problems.extend(_validate_failed_accounts(doc["failedAccounts"]))

    for index, event in enumerate(events):
        problems.extend(_validate_event(index, event))

    if not problems:
        # Measured as write_atomic writes it.
        size = len(json.dumps(doc, ensure_ascii=False, indent=2).encode("utf-8"))
        if size > MAX_DOCUMENT_BYTES:
            problems.append("document is %.1f MB, more than %d MB"
                            % (size / (1024 * 1024), MAX_DOCUMENT_BYTES // (1024 * 1024)))

    return problems


def _validate_suggestions(suggestions):
    if not isinstance(suggestions, list):
        return ["guestSuggestions must be a list"]
    problems = []
    for index, item in enumerate(suggestions):
        where = f"guestSuggestions[{index}]"
        if not isinstance(item, dict):
            problems.append(f"{where} is not an object")
            continue
        if not isinstance(item.get("email"), str) or not item.get("email"):
            problems.append(f"{where}.email must be a non-empty string")
        if "name" in item and not isinstance(item["name"], str):
            problems.append(f"{where}.name must be a string when present")
    return problems


def _validate_writable(writable):
    if not isinstance(writable, list):
        return ["writableCalendars must be a list"]
    problems = []
    for index, calendar in enumerate(writable):
        where = f"writableCalendars[{index}]"
        if not isinstance(calendar, dict):
            problems.append(f"{where} is not an object")
            continue
        for field in ("id", "name", "color"):
            value = calendar.get(field)
            if not isinstance(value, str) or not value:
                problems.append(f"{where}.{field} must be a non-empty string")
        if "googleAccount" in calendar and not isinstance(calendar["googleAccount"], str):
            problems.append(f"{where}.googleAccount must be a string when present")
        lacks = calendar.get("lacks", [])
        if not isinstance(lacks, list) or not all(isinstance(item, str) for item in lacks):
            problems.append(f"{where}.lacks must be a list of strings when present")
    return problems


def _validate_event(index, event):
    where = f"events[{index}]"
    if not isinstance(event, dict):
        return [f"{where} is not an object"]

    problems = []
    for field in EVENT_FIELDS:
        if field not in event:
            problems.append(f"{where}.{field} is missing")

    if not isinstance(event.get("allDay"), bool):
        problems.append(f"{where}.allDay must be a boolean")

    date_key = event.get("dateKey")
    if not isinstance(date_key, str) or not _DATE_KEY.match(date_key):
        problems.append(f"{where}.dateKey must look like YYYY-MM-DD")

    color = event.get("color")
    if not isinstance(color, str) or not _COLOR.match(color):
        problems.append(f"{where}.color must look like #rrggbb")

    for field in ("id", "calendarId", "calendarName", "start", "end", "title"):
        if field in event and not isinstance(event[field], str):
            problems.append(f"{where}.{field} must be a string")

    for field in _OPTIONAL_STRING_FIELDS:
        if field in event and not isinstance(event[field], str):
            problems.append(f"{where}.{field} must be a string when present")

    for field in ("meetingUrl", "eventUrl"):
        value = event.get(field)
        if isinstance(value, str) and value and not is_https_url(value):
            problems.append(f"{where}.{field} must be an https URL")

    if "reminders" in event and not _is_minutes_list(event["reminders"]):
        problems.append(f"{where}.reminders must be a list of non-negative integers when present")

    return problems


def _is_minutes_list(value):
    # bool is an int subclass, and true is not a number of minutes.
    return isinstance(value, list) and all(
        isinstance(m, int) and not isinstance(m, bool) and m >= 0 for m in value
    )


def _validate_failed_accounts(accounts):
    if not isinstance(accounts, list):
        return ["failedAccounts must be a list"]
    for index, account in enumerate(accounts):
        if (not isinstance(account, dict) or not isinstance(account.get("email"), str)
                or not isinstance(account.get("primary"), bool)):
            return [f"failedAccounts[{index}] must be {{email: string, primary: bool}}"]
    return []
