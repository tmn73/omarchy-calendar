"""Turn Google Calendar event resources into contract rows.

Pure functions only. No I/O, no subprocess, no clock reads. Everything this
module needs is passed in, which is what makes the timezone behaviour
testable without freezing time.
"""

import re
import urllib.parse
from datetime import date, datetime, time, timedelta

from .contract import is_https_url
from .plaintext import description_text

NO_TITLE = "(no title)"

# A calendar source is someone else's server, and every row repeats these
# fields once for each day the event covers. These caps keep one event from
# filling the events file; contract.MAX_DOCUMENT_BYTES caps the whole file.
TITLE_LIMIT = 500
LOCATION_LIMIT = 500
NAME_LIMIT = 200
URL_LIMIT = 2048
# An id is cut by no one: a longer one leaves the event out, since a cut id
# would edit the wrong event or none.
ID_LIMIT = 1024
REMINDER_LIMIT = 10
# Google's four answers to an invitation. Anything else is left blank.
RESPONSE_STATUSES = ("needsAction", "declined", "tentative", "accepted")


def clip(value, limit):
    text = str(value or "")
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def _https_only(value):
    """The URL if the widget may launch it, else blank.

    Links come from whoever sent the invitation, not from the user, so
    anything else is dropped rather than handed to the widget.
    """
    text = str(value or "").strip()
    return text if len(text) <= URL_LIMIT and is_https_url(text) else ""


# Video links written into an event's text rather than attached as a
# conference: an invitation forwarded by email, or pasted by hand. Free text
# can link anywhere, so only known meeting hosts become a Join button.
_URL_TAIL = r"[^\s\"'<>)\]\\]+"
_TEXT_MEETING_URL = re.compile(
    r"https://(?:"
    r"meet\.google\.com/[a-z]{3,4}-[a-z]{4}-[a-z]{3,4}"
    r"|(?:[\w-]+\.)*zoom\.us/(?:j|my|w)/" + _URL_TAIL +
    r"|teams\.microsoft\.com/l/meetup-join/" + _URL_TAIL +
    r"|teams\.live\.com/meet/" + _URL_TAIL +
    r"|(?:[\w-]+\.)*webex\.com/" + _URL_TAIL +
    r"|meet\.jit\.si/" + _URL_TAIL +
    r"|whereby\.com/" + _URL_TAIL +
    r")",
    re.IGNORECASE,
)


# Outlook rewrites every link in an invitation through Safe Links, so the
# Teams address arrives as https://eur02.safelinks.protection.outlook.com/
# ...?url=https%3A%2F%2Fteams.microsoft.com%2F... and the meeting hosts above
# never match. The real address is the url parameter, decoded once.
_SAFE_LINK = re.compile(
    r"https://(?:[\w-]+\.)*safelinks\.protection\.outlook\.com/" + _URL_TAIL,
    re.IGNORECASE,
)


def _unwrap_safe_links(text):
    def unwrap(match):
        query = urllib.parse.urlsplit(match.group(0)).query
        wrapped = urllib.parse.parse_qs(query).get("url", [""])[0]
        return wrapped or match.group(0)

    return _SAFE_LINK.sub(unwrap, text)


def _meeting_url_in_text(*texts):
    for text in texts:
        match = _TEXT_MEETING_URL.search(_unwrap_safe_links(str(text or "")))
        if match:
            found = _https_only(match.group(0).rstrip(".,;:!?"))
            if found:
                return found
    return ""


def _meeting_url(gevent):
    """The video link for an event, preferring the one Google resolves itself."""
    direct = _https_only(gevent.get("hangoutLink"))
    if direct:
        return direct

    conference = gevent.get("conferenceData") or {}
    for entry in conference.get("entryPoints") or []:
        if entry.get("entryPointType") == "video":
            found = _https_only(entry.get("uri"))
            if found:
                return found

    # Location first: it is where people paste the link on purpose, while a
    # description may also mention some other meeting.
    return _meeting_url_in_text(gevent.get("location"), gevent.get("description"))


def _response_status(gevent):
    """The user's own answer to the invitation, blank when not invited.

    Google marks the user's own row in `attendees` with self: true. An event
    the user created alone has no attendees at all.
    """
    for attendee in gevent.get("attendees") or []:
        if attendee.get("self"):
            status = str(attendee.get("responseStatus") or "")
            return status if status in RESPONSE_STATUSES else ""
    return ""


def _popup_minutes(entries):
    """Sorted unique minutes-before-start of the popup entries in `entries`.

    Email reminders are left out: the widget can only raise a notification.
    """
    minutes = set()
    for entry in entries or []:
        if entry.get("method") != "popup":
            continue
        value = entry.get("minutes")
        if isinstance(value, int) and not isinstance(value, bool) and value >= 0:
            minutes.add(value)
    return sorted(minutes)[:REMINDER_LIMIT]


def _reminders(gevent, calendar):
    """Minutes before the start at which the user wants a popup.

    An event that follows its calendar's defaults says only useDefault; the
    defaults themselves live on the calendar, so the backend hands them over
    as the calendar's defaultReminders.
    """
    settings = gevent.get("reminders") or {}
    if settings.get("useDefault"):
        return _popup_minutes(calendar.get("defaultReminders"))
    return _popup_minutes(settings.get("overrides"))


def row_order(row):
    """Sort key for contract rows: by day, then start, then title."""
    return (row["dateKey"], row["start"], row["title"])


def normalize_all(gevents, calendar, tz, window=None):
    """Normalize a list of Google events, flattening the per-day rows."""
    rows = []
    for gevent in gevents:
        rows.extend(normalize_event(gevent, calendar, tz, window))
    return rows


def normalize_event(gevent, calendar, tz, window=None):
    """Return one contract row per local day this event covers.

    Consumers can identify an event by calendarId and id, and an individual
    row by including dateKey for events that span days.

    `window` is the (first, last) local dates the sync fetched. Days outside
    it get no row: the widget never shows them, and an event that ends in the
    year 9998 would otherwise cost millions of rows. The rows keep the event's
    real start and end.
    """
    if gevent.get("status") == "cancelled":
        return []

    start_node = gevent.get("start") or {}
    if not start_node:
        return []

    end_node = gevent.get("end") or start_node

    try:
        start_dt, all_day = _parse_endpoint(start_node, tz)
        end_dt, _ = _parse_endpoint(end_node, tz)
    except (KeyError, ValueError, TypeError):
        return []

    # A zero-length timed event (end == start) is a legal marker; one that
    # ends before it begins is not. An all-day end that is not after its
    # start is kept, though: the API does return one-day markers that way,
    # and Google Calendar shows them, so _covered_days gives them their day.
    if not all_day and end_dt < start_dt:
        return []

    event_id = str(gevent.get("id", ""))
    if len(event_id) > ID_LIMIT or len(str(calendar["id"])) > ID_LIMIT:
        return []
    title = clip((gevent.get("summary") or "").strip(), TITLE_LIMIT) or NO_TITLE
    location = clip(gevent.get("location"), LOCATION_LIMIT)
    start_iso = start_dt.isoformat()
    end_iso = end_dt.isoformat()

    meeting_url = _meeting_url(gevent)
    event_url = _https_only(gevent.get("htmlLink"))
    account = calendar.get("googleAccount")
    account_hint = {"googleAccount": account} if (meeting_url or event_url) and account else {}
    event_type = clip(gevent.get("eventType"), NAME_LIMIT)
    response_status = _response_status(gevent)
    description = description_text(gevent.get("description"))
    reminders = _reminders(gevent, calendar)

    return [
        {
            "id": event_id,
            "calendarId": calendar["id"],
            "calendarName": clip(calendar["name"], NAME_LIMIT),
            "color": calendar["color"],
            "dateKey": day.isoformat(),
            "start": start_iso,
            "end": end_iso,
            "allDay": all_day,
            "title": title,
            "location": location,
            "meetingUrl": meeting_url,
            **account_hint,
            "eventUrl": event_url,
            "eventType": event_type,
            "responseStatus": response_status,
            "description": description,
            "reminders": reminders,
        }
        for day in _covered_days(start_dt, end_dt, all_day, window)
    ]


def _parse_endpoint(node, tz):
    """Return (aware datetime in tz, is_all_day) for a Google start/end node."""
    if "date" in node:
        parsed = date.fromisoformat(node["date"])
        return datetime(parsed.year, parsed.month, parsed.day, tzinfo=tz), True
    parsed_dt = datetime.fromisoformat(node["dateTime"])
    if parsed_dt.tzinfo is None:
        # A naive dateTime has no offset. Guessing the system timezone
        # would make output depend on the machine running this code, so
        # treat it as unusable instead.
        raise ValueError("dateTime has no timezone offset")
    return parsed_dt.astimezone(tz), False


def _covered_days(start_dt, end_dt, all_day, window=None):
    """Inclusive list of local dates the event occupies, within `window`."""
    first = start_dt.date()

    if all_day:
        # Google's all-day end.date is exclusive.
        last = end_dt.date() - timedelta(days=1)
    else:
        last = end_dt.date()
        # Ending exactly at midnight means the event never occupied that day.
        if end_dt.timetz().replace(tzinfo=None) == time(0, 0) and last > first:
            last -= timedelta(days=1)

    if last < first:
        last = first

    if window:
        first = max(first, window[0])
        last = min(last, window[1])

    days = []
    cursor = first
    while cursor <= last:
        days.append(cursor)
        cursor += timedelta(days=1)
    return days
