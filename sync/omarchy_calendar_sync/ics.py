"""iCalendar feeds as a calendar source.

Why this exists alongside gws and eds: Google publishes every calendar at a
private iCal address (Settings > your calendar > Integrate calendar > Secret
address in iCal format). Reading that needs no Google Cloud project, no OAuth
client, no consent screen and no refresh token, just the URL. The trade is
that it is read only, and Google refreshes the feed on its own schedule, so a
change can take a while to show up.

Any other https iCal feed (Nextcloud, Outlook, Fastmail, an iCloud public
calendar's webcal:// link) works the same way.

Like eds, this emits Google event resources (see resources.py) rather than
contract rows.

The icalendar imports are deliberately lazy, so the module stays importable
on a machine without python-icalendar and python-recurring-ical-events.
"""

import base64
import functools
import hashlib
import http.client
import ipaddress
import re
import socket
import string
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta

from . import budget
from .bounded import NO_REDIRECT_OPENER, NoRedirect, read_body
from .errors import SyncError
from .localzone import resolve_local_timezone
from .resources import build_event

FETCH_TIMEOUT = 30
# A feed carries no colour of its own, so each one takes the next of
# Google's calendar colours, keeping two feeds apart on the grid.
FEED_COLORS = ("#4285f4", "#f6bf26", "#33b679", "#e67c73", "#8e24aa", "#f4511e", "#039be5", "#7986cb")
# iCloud's public feeds (pNN-caldav.icloud.com/published/...) answer
# 400 Bad Request to a non-browser User-Agent.
USER_AGENT = "Mozilla/5.0"


class IcsError(SyncError):
    """A feed could not be fetched or parsed."""


class IcsMissing(IcsError):
    """python-icalendar or python-recurring-ical-events is not installed."""


def _drop_mapped_timezones(text, mapped):
    """Cut every VTIMEZONE whose TZID is in `mapped`. One forward pass with
    str.find, so a feed full of unterminated blocks costs time linear in its
    size (a lazy regex rescanned to the end of the text for each one)."""
    out = []
    pos = 0
    while True:
        start = text.find("BEGIN:VTIMEZONE", pos)
        if start == -1:
            break
        end = text.find("END:VTIMEZONE", start)
        if end == -1:
            break
        stop = end + len("END:VTIMEZONE")
        if text.startswith("\r\n", stop):
            stop += 2
        elif text.startswith("\n", stop):
            stop += 1
        found = re.search(r"^TZID:(.+?)\r?$", text[start:stop], flags=re.M)
        out.append(text[pos:start])
        if not (found and found.group(1) in mapped):
            out.append(text[start:stop])
        pos = stop
    out.append(text[pos:])
    return "".join(out)


def _windows_tzids_to_iana(body):
    """Outlook feeds name their zones the Windows way ("Romance Standard
    Time") and define each one with rules that start in 1601. icalendar builds
    a zone from that definition, and every offset lookup walks the transitions
    since 1601, so expanding an ordinary work calendar took ~50 s of CPU.
    Swap each Windows id that has an IANA equivalent for that id and drop its
    VTIMEZONE, so tzdata is used instead. Ids without an equivalent, or whose
    IANA zone this machine lacks, are left as they were."""
    try:
        from zoneinfo import ZoneInfo
        from icalendar.timezone.windows_to_olson import WINDOWS_TO_OLSON
    except ImportError:
        return body
    was_bytes = isinstance(body, (bytes, bytearray))
    text = bytes(body).decode("utf-8", "replace") if was_bytes else body
    if "BEGIN:VTIMEZONE" not in text:
        return body
    # Unfold content lines (RFC 5545 3.1) so a TZID never spans two lines.
    text = re.sub(r"\r?\n[ \t]", "", text)
    mapped = {}
    for tzid in set(re.findall(r"^TZID:(.+?)\r?$", text, flags=re.M)):
        iana = WINDOWS_TO_OLSON.get(tzid.strip())
        if not iana:
            continue
        try:
            ZoneInfo(iana)
        except Exception:
            continue
        mapped[tzid] = iana
    if not mapped:
        return body

    text = _drop_mapped_timezones(text, mapped)
    for tzid, iana in mapped.items():
        text = re.sub(r'TZID="?%s"?(?=[:;])' % re.escape(tzid), "TZID=" + iana, text)
    return text.encode("utf-8") if was_bytes else text


def _load_libs():
    try:
        import icalendar
        import recurring_ical_events

        return icalendar, recurring_ical_events
    except ImportError as error:
        raise IcsMissing(
            "%s; install python-icalendar and python-recurring-ical-events"
            % error
        ) from error


def feed_url(value):
    """The fetchable URL for a configured feed. webcal:// is https://."""
    text = str(value or "").strip()
    if text.startswith("webcal://"):
        text = "https://" + text[len("webcal://"):]
    return text


def redact(url):
    """A URL safe to log. The path of a private feed is the credential.

    Split rather than counted on a slash: a feed URL can carry its secret in
    the userinfo ("https://user:pass@host/feed.ics") or in a query with no
    path at all ("https://host?token=..."), and neither is part of the host
    that is safe to print. The port is kept: it tells two feeds on one
    machine apart. Never raises, because calendars() calls it while it
    handles the error of a broken feed."""
    try:
        parts = urllib.parse.urlsplit(feed_url(url))
        host, port = parts.hostname, parts.port
    except ValueError:
        return "(malformed url)"
    if not host:
        return "(no url)"
    if "@" in parts.netloc and "@" in parts.path + parts.query + parts.fragment:
        # "https://me:p@ss/word@host/": what parses as the host is a piece
        # of the password.
        return "(malformed url)"
    if ":" in host:
        host = "[%s]" % host
    return "%s://%s%s/..." % (parts.scheme, host, ":%d" % port if port else "")


def feed_id(url):
    """A stable calendar id that does not leak the secret URL into the file."""
    return "ics-" + hashlib.sha256(feed_url(url).encode()).hexdigest()[:12]


SECRET_HINT = (
    "use \"Secret address in iCal format\" under Settings > the calendar > "
    "Integrate calendar; it looks like .../ical/<id>/private-<code>/basic.ics"
)


MALFORMED = "the address is malformed, or has a user name, a password or a space in it"


def has_userinfo(url):
    """Whether the address holds a user name or password. urllib does not
    sign in with it: it takes it for a part of the host name, and would send
    it to the DNS server. A ValueError when the address cannot be parsed."""
    return "@" in urllib.parse.urlsplit(url).netloc


def _local_http(url):
    """Plain http to this machine, which never crosses the network. An
    address that cannot be parsed is not."""
    try:
        parts = urllib.parse.urlsplit(url)
    except ValueError:
        return False
    return parts.scheme == "http" and parts.hostname in ("localhost", "127.0.0.1", "::1")


def url_problem(value):
    """Why a URL is not a usable feed, or blank when it looks fine.

    Google shows the public address and the embed link right beside the
    secret one, and both are easy to copy by mistake.
    """
    url = feed_url(value)
    if not url.startswith("https://") and not _local_http(url):
        # The secret address is the password, and plain http shows it to
        # anyone on the network.
        return "expected an https:// or webcal:// address"
    if "calendar.google.com" in url:
        if "/embed" in url:
            return "that is the embed link, a web page rather than a feed; " + SECRET_HINT
        if "/public/" in url:
            return ("that is the public address, which only works for a "
                    "calendar shared publicly; " + SECRET_HINT)
    return ""


_GOOGLE_HOSTS = ("calendar.google.com", "www.google.com")
_GOOGLE_FEED_PATH = re.compile(r"^/calendar/ical/([^/]+)/(?:private-[^/]+|public)/basic\.ics$")
_GOOGLE_UID_SUFFIX = "@google.com"


def google_calendar_id(url):
    """The Google calendar id a feed URL belongs to, or blank for other feeds."""
    parts = urllib.parse.urlsplit(feed_url(url))
    match = _GOOGLE_FEED_PATH.match(parts.path)
    if parts.hostname not in _GOOGLE_HOSTS or not match:
        return ""
    return urllib.parse.unquote(match.group(1))


def google_event_url(uid, calendar_id):
    """Google Calendar's page for an event, or blank when it cannot be built.

    The feed carries no link, but Google's own link is the event id and the
    calendar id, space separated, in unpadded base64url. The id is the UID
    minus "@google.com"; an event imported from elsewhere keeps a foreign UID
    and an id the feed never reveals. A recurring event's UID names the
    series, so every occurrence opens the series.
    """
    if not calendar_id or not uid.endswith(_GOOGLE_UID_SUFFIX):
        return ""
    event_id = uid[: -len(_GOOGLE_UID_SUFFIX)]
    eid = base64.urlsafe_b64encode(("%s %s" % (event_id, calendar_id)).encode())
    return "https://calendar.google.com/calendar/event?eid=" + eid.decode().rstrip("=")


def parse_feeds(raw):
    """Normalize the `ics` config value into a list of {url, name, color}.

    Accepts a single URL string, a list of URL strings, or a list of objects
    with `url` and optional `name` and `color`.
    """
    if isinstance(raw, (str, dict)):
        raw = [raw]
    feeds = []
    for entry in raw or []:
        if isinstance(entry, str):
            entry = {"url": entry}
        if not isinstance(entry, dict):
            continue
        url = feed_url(entry.get("url"))
        if not url:
            continue
        feeds.append(
            {
                "url": url,
                "name": str(entry.get("name") or "").strip(),
                "color": str(entry.get("color") or "").strip(),
            }
        )
    return feeds


# _http_get follows redirects itself, one checked hop at a time, and never
# reads the body of a redirect answer.
MAX_REDIRECTS = 5
_REDIRECT_CODES = (301, 302, 303, 307, 308)


class LocalAddressRefused(ValueError):
    """A redirect led to an address that is not on the internet. A
    ValueError, so calendars() skips only this feed."""


def _addresses(host, port):
    """Every address of host, resolved once for one connection."""
    return socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)


def _is_global(address):
    return ipaddress.ip_address(address.split("%", 1)[0]).is_global


def _candidates(infos, allow_local):
    """The addresses a connection may use: the internet ones, and only
    those, so a name with one internet and one local address never reaches
    the local one. A host with no internet address at all is used only when
    a local destination is allowed."""
    public = [info for info in infos if _is_global(info[4][0])]
    if public:
        return public
    return list(infos) if allow_local else []


class _CheckedHTTPSConnection(http.client.HTTPSConnection):
    """Resolves the host once, checks those addresses, and connects to the
    address it checked, so DNS cannot answer differently in between. The
    name still goes to TLS, for SNI and the certificate check."""

    def __init__(self, host, port=None, *, allow_local, outcome, **kwargs):
        super().__init__(host, port, **kwargs)
        self._allow_local = allow_local
        self._outcome = outcome

    def connect(self):
        candidates = _candidates(_addresses(self.host, self.port), self._allow_local)
        if not candidates:
            raise LocalAddressRefused(
                "%s resolves to a local address, and a feed on the internet may not lead there" % self.host)
        error = OSError("cannot connect to %s" % self.host)
        for family, kind, proto, _name, address in candidates:
            sock = socket.socket(family, kind, proto)
            try:
                sock.settimeout(self.timeout)
                sock.connect(address)
                self.sock = self._context.wrap_socket(sock, server_hostname=self.host)
            except OSError as caught:
                sock.close()
                error = caught
                continue
            self._outcome["local"] = not _is_global(address[0])
            return
        raise error


class _CheckedHTTPSHandler(urllib.request.HTTPSHandler):
    def __init__(self, allow_local, outcome):
        super().__init__()
        self._connection = functools.partial(
            _CheckedHTTPSConnection, allow_local=allow_local, outcome=outcome)

    def https_open(self, req):
        return self.do_open(self._connection, req, context=self._context)


def _checked_opener(allow_local, outcome):
    """No proxy, no automatic redirect, and https through the checked
    connection. Plain http is only ever to this machine."""
    return urllib.request.build_opener(
        urllib.request.ProxyHandler({}), NoRedirect, _CheckedHTTPSHandler(allow_local, outcome))


def _behind_proxy(url):
    """True when the environment sends this request through a proxy. The
    proxy resolves the name itself, so no address can be checked."""
    parts = urllib.parse.urlsplit(url)
    return (parts.scheme in urllib.request.getproxies()
            and not urllib.request.proxy_bypass(parts.hostname or ""))


def _quoted(location):
    """The Location header as urllib sent it on: a space or a byte outside
    ASCII becomes %XX, so a feed with one in its path still works."""
    parts = urllib.parse.urlparse(location)
    if not parts.path and parts.netloc:
        parts = parts._replace(path="/")
    return urllib.parse.quote(urllib.parse.urlunparse(parts), encoding="iso-8859-1",
                              safe=string.punctuation)


def _redirect_target(current, location):
    """Where a redirect may lead: https, or plain http between addresses
    on this machine. Which addresses the next hop may reach is checked on
    its connection. A ValueError, so calendars() skips only this feed."""
    target = urllib.parse.urljoin(current, _quoted(location))
    if _local_http(current) and _local_http(target):
        return target
    if not target.startswith("https://"):
        raise ValueError("the feed redirected to %s, which is not https" % redact(target))
    return target


def _http_get(url):
    if not url.startswith("https://") and not _local_http(url):
        # A ValueError, so calendars() skips only this feed.
        raise ValueError("plain http would send the secret address in clear; use https")
    # The address in the config is the user's own choice, so it may be on
    # this machine or a local network. After it, a hop may reach a local
    # address only when the hop before it connected to one.
    allow_local = True
    for hop in range(MAX_REDIRECTS + 1):
        try:
            refused = has_userinfo(url)
        except ValueError:
            # Its text can quote the user name and password of the address.
            refused = True
        if refused:
            raise ValueError("cannot request %s: %s" % (redact(url), MALFORMED))
        outcome = {"local": _local_http(url)}
        proxied = _behind_proxy(url)
        if proxied and hop > 0:
            # Refused before it is sent: the proxy would resolve the name and
            # reach an address that no check has seen.
            raise ValueError("the feed redirected to %s, which goes through a proxy; "
                             "put that address in the config" % redact(url))
        opener = NO_REDIRECT_OPENER if proxied else _checked_opener(allow_local, outcome)
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with opener.open(request, timeout=FETCH_TIMEOUT) as response:
                # ResponseTooLarge is a ValueError, so calendars() skips only this feed.
                return read_body(response)
        except (http.client.InvalidURL, UnicodeError):
            # The library quotes the part it refused, which can be the password
            # or the secret path, so its text stays out of the message.
            raise ValueError("cannot request %s: %s" % (redact(url), MALFORMED)) from None
        except urllib.error.HTTPError as error:
            location = error.headers.get("Location") if error.code in _REDIRECT_CODES else None
            error.close()
            if not location:
                raise
            url = _redirect_target(url, location)
            allow_local = outcome.get("local", False)
    raise ValueError("the feed redirected more than %d times" % MAX_REDIRECTS)


def to_node(value, local_tz):
    """A date or datetime from icalendar as a Google start/end node.

    A floating time (no TZID, no Z) means "local time wherever you are" in
    iCalendar, so it is pinned to the local zone rather than refused.
    """
    if isinstance(value, datetime):
        if value.tzinfo is None:
            value = value.replace(tzinfo=local_tz)
        return {"dateTime": value.isoformat()}
    if isinstance(value, date):
        return {"date": value.isoformat()}
    return None


def _text(component, name):
    value = component.get(name)
    return str(value) if value is not None else ""


def _own_partstat(component, identity):
    """The PARTSTAT of the attendee matching `identity`, or blank."""
    if not identity:
        return ""
    wanted = "mailto:%s" % identity.strip().lower()
    attendees = component.get("ATTENDEE")
    if attendees is None:
        return ""
    if not isinstance(attendees, list):
        attendees = [attendees]
    for attendee in attendees:
        if str(attendee).strip().lower() == wanted:
            return str(getattr(attendee, "params", {}).get("PARTSTAT", ""))
    return ""


def _popup_reminders(component):
    """Minutes before the start of the VALARMs that show or sound something.

    Alarms tied to the end or to an absolute time are left out: the contract
    counts back from the start. EMAIL alarms are not the widget's to raise.
    """
    minutes = set()
    for alarm in component.walk("VALARM"):
        if str(alarm.get("ACTION") or "").upper() not in ("DISPLAY", "AUDIO"):
            continue
        # getattr: a malformed TRIGGER must cost one alarm, not the whole sync.
        trigger = alarm.get("TRIGGER")
        related = getattr(trigger, "params", {}).get("RELATED", "START")
        if str(related).upper() != "START":
            continue
        offset = getattr(trigger, "dt", None)
        if isinstance(offset, timedelta) and offset <= timedelta(0):
            minutes.add(int(-offset.total_seconds()) // 60)
    return sorted(minutes)


def occurrence_to_event(component, local_tz, identity="", calendar_id=""):
    """One expanded VEVENT occurrence as a Google event resource.

    `calendar_id` is the Google calendar the feed belongs to, blank for a
    feed from anywhere else.
    """
    start = component.get("DTSTART")
    if start is None:
        return None
    start_value = start.dt

    end_value = None
    if component.get("DTEND") is not None:
        end_value = component["DTEND"].dt
    elif component.get("DURATION") is not None:
        end_value = start_value + component["DURATION"].dt
    elif isinstance(start_value, datetime):
        end_value = start_value
    else:
        # RFC 5545: an all-day event without DTEND lasts one day.
        end_value = start_value + timedelta(days=1)

    start_node = to_node(start_value, local_tz)
    end_node = to_node(end_value, local_tz)
    if start_node is None:
        return None

    uid = _text(component, "UID")
    cancelled = _text(component, "STATUS").upper() == "CANCELLED"
    return build_event(
        uid=uid,
        start_node=start_node,
        end_node=end_node,
        summary=_text(component, "SUMMARY"),
        location=_text(component, "LOCATION"),
        description=_text(component, "DESCRIPTION"),
        status="cancelled" if cancelled else "",
        conference_url=_text(component, "X-GOOGLE-CONFERENCE"),
        partstat=_own_partstat(component, identity),
        reminders=_popup_reminders(component),
        html_link=google_event_url(uid, calendar_id),
    )


class Ics:
    """A calendar client backed by one or more iCalendar URLs.

    Presents the same surface as Gws and Eds -- check, version, calendars,
    events -- so cli.run drives it without knowing which it has.
    """

    SOURCE_NAME = "ics"

    # Feeds are read only.
    can_write = False

    def __init__(self, feeds, identity="", fetch=None, local_tz=None):
        self._feeds = parse_feeds(feeds)
        self._identity = identity
        self._fetch = fetch or _http_get
        self._local_tz = local_tz if local_tz is not None else resolve_local_timezone()
        # Feed id -> (parsed calendar, Google calendar id or blank).
        self._parsed = {}

    def version(self):
        icalendar, _rie = _load_libs()
        parts = []
        for piece in str(getattr(icalendar, "__version__", "0")).split("."):
            digits = "".join(ch for ch in piece if ch.isdigit())
            parts.append(int(digits or 0))
        return tuple(parts[:3]) or (0,)

    def check(self):
        _load_libs()
        if not self._feeds:
            raise IcsError(
                "no feeds configured; add your calendar's secret iCal address "
                "under \"ics\" in ~/.config/omarchy/calendar-sync.json"
            )

    def calendars(self):
        icalendar, _rie = _load_libs()
        found = []
        failures = []
        for position, feed in enumerate(self._feeds):
            url = feed["url"]
            try:
                body = self._fetch(url)
                body = _windows_tzids_to_iana(body)
                calendar = icalendar.Calendar.from_ical(body)
            except (urllib.error.URLError, OSError, ValueError, http.client.HTTPException) as error:
                # One broken feed must not sink the others.
                problem = url_problem(url)
                reason = "%s (%s)" % (error, problem) if problem else str(error)
                failures.append("%s: %s" % (redact(url), reason))
                print("skipping %s: %s" % (redact(url), reason))
                continue

            ident = feed_id(url)
            self._parsed[ident] = (calendar, google_calendar_id(url))
            found.append(
                {
                    "id": ident,
                    "name": feed["name"]
                    or _text(calendar, "X-WR-CALNAME")
                    or redact(url),
                    "color": feed["color"]
                    or _text(calendar, "X-APPLE-CALENDAR-COLOR")
                    or FEED_COLORS[position % len(FEED_COLORS)],
                }
            )

        if failures and not found:
            # Every feed failed. Writing an empty file would wipe the panel.
            raise IcsError("; ".join(failures))
        return found

    def events(self, calendar_id, time_min, time_max):
        _icalendar, rie = _load_libs()
        if calendar_id not in self._parsed:
            raise IcsError("calendar %s was never fetched" % calendar_id)
        calendar, google_id = self._parsed[calendar_id]

        start = datetime.fromisoformat(time_min)
        end = datetime.fromisoformat(time_max)
        try:
            occurrences = budget.occurrences(rie, calendar, start, end)
        except budget.TooManyEvents:
            raise
        except Exception as error:
            raise IcsError("cannot expand %s: %s" % (calendar_id, error))

        events = []
        for component in occurrences:
            event = occurrence_to_event(component, self._local_tz, self._identity, google_id)
            if event is not None:
                events.append(event)
        return events

    def auth_hint(self, _cfg):
        return (
            "check the feed URL in ~/.config/omarchy/calendar-sync.json; a "
            "Google secret address stops working if it is reset in Google "
            "Calendar settings"
        )
