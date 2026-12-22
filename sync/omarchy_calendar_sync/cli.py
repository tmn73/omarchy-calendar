"""Entry point. Orchestrates config, a backend, normalization, and the write."""

import argparse
import json
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from . import config as config_module
from . import budget, contract, normalize, suggestions
from .caldav import Caldav
from .caldir import Caldir
from .eds import Eds
from .errors import CalendarUnavailable, SyncError
from .gws import Gws, GwsAccounts
from .ics import Ics
from .localzone import resolve_local_timezone

EXIT_OK = 0
EXIT_SYNC_FAILED = 1
EXIT_BAD_CONFIG = 2
# Another try would end the same way: the time, memory or size limits, or an
# invalid document.
EXIT_WILL_NOT_RECOVER = 3


def write_atomic(path, doc):
    """Write JSON so a reader never observes a partial file."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)

    handle, temp_name = tempfile.mkstemp(dir=str(path.parent), suffix=".tmp")
    try:
        with os.fdopen(handle, "w") as stream:
            json.dump(doc, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temp_name, path)
    except BaseException:
        Path(temp_name).unlink(missing_ok=True)
        raise


def occurrence_key(gevent):
    """Identity of one occurrence, shared by its copies in several calendars.

    An event you can see from two calendars is returned once per calendar,
    and listing it twice is noise.

    iCalUID alone is NOT a safe key. Every instance of a recurring series
    carries the same one, verified against live data: a daily standup came
    back as five events with five distinct ids and a single shared iCalUID.
    Keying on it alone would collapse the whole series into one entry.

    The start instant is what separates instances of a series while still
    matching the same occurrence seen from two different calendars.

    Returns None when the event carries no iCalUID, which means never
    deduplicate it. Dropping a real event is worse than showing it twice.
    """
    uid = gevent.get("iCalUID")
    if not uid:
        return None

    start = gevent.get("start") or {}
    timed_start = start.get("dateTime")
    if timed_start:
        # The same occurrence can arrive in different calendar time zones.
        try:
            instant = datetime.fromisoformat(timed_start)
            if instant.tzinfo is not None:
                timed_start = instant.astimezone(timezone.utc).isoformat()
        except (TypeError, ValueError, OverflowError):
            pass
    return (uid, timed_start or start.get("date"))


def _drop_duplicates(gevents, seen):
    """Filter events already seen in an earlier calendar. Mutates `seen`.

    First occurrence wins. The primary calendar goes first and the rest
    follow by name, so which copy survives is stable across runs rather than
    depending on Google's order.
    """
    fresh = []
    for gevent in gevents:
        key = occurrence_key(gevent)
        if key is not None:
            if key in seen:
                continue
            seen.add(key)
        fresh.append(gevent)
    return fresh


class _EverythingSkipped(SyncError):
    """Every calendar was left out by a budget or a limit."""


def _rows_within_budget(gevents, calendar, tz, window, rows_so_far, bytes_so_far=0):
    """The rows of one calendar and their size, or None as soon as the sync
    would pass budget.MAX_ROWS or budget.MAX_ROW_BYTES. Stops early, so the
    rows past the budget never exist."""
    rows = []
    size = 0
    for gevent in gevents:
        new = normalize.normalize_event(gevent, calendar, tz, window)
        size += sum(len(json.dumps(row, ensure_ascii=False).encode("utf-8")) for row in new)
        rows.extend(new)
        if rows_so_far + len(rows) > budget.MAX_ROWS or bytes_so_far + size > budget.MAX_ROW_BYTES:
            return None
    return rows, size


def _prefer_calendar_routes(calendars, write):
    """Order routes to each shared calendar without reordering other calendars."""
    roles = {"freeBusyReader": 1, "reader": 2, "writerWithoutPrivateAccess": 2, "writer": 3, "owner": 3}
    groups = {}
    for i, calendar in enumerate(calendars):
        groups.setdefault(calendar.get("originalId", calendar["id"]), []).append(i)
    for slots in groups.values():
        if len(slots) < 2:
            continue
        routes = sorted(
            (calendars[i] for i in slots),
            key=lambda c: (bool(write and c.get("writable")), roles.get(c.get("accessRole"), 0)),
            reverse=True,
        )
        for i, calendar in zip(slots, routes):
            calendars[i] = calendar


def run(client, cfg, now, out_path, local_tz):
    """Fetch, normalize, write. Returns a process exit code."""
    try:
        client.check()
        calendars = config_module.select_calendars(client.calendars(), cfg)
        discovery_error = getattr(client, "calendar_discovery_error", None)
        if not calendars and discovery_error is not None:
            raise discovery_error
        # Your own copy of a shared event carries your title, colour and
        # answer. A colleague's copy can carry none of them (a calendar shared
        # as free/busy has no titles), so the primary calendar wins the
        # dedup. Where two accounts have their own copy, prefer the original
        # sign-in so adding an account keeps the events already on display.
        calendars.sort(key=lambda c: (not c.get("primary"), bool(c.get("qualifiedName"))))
        _prefer_calendar_routes(calendars, cfg.get("write"))
        time_min, time_max = config_module.window_bounds(cfg, now)
        window = config_module.window_dates(cfg, now, local_tz)

        rows = []
        row_bytes = 0
        seen = set()
        fetched = []
        unavailable = {}
        synced_routes = {}
        # Calendars left out on purpose: never offered for writing either.
        skipped = set()
        for calendar in calendars:
            original_id = calendar.get("originalId", calendar["id"])
            if original_id in synced_routes:
                continue
            name = normalize.clip(calendar["name"], normalize.NAME_LIMIT)
            if len(str(calendar["id"])) > normalize.ID_LIMIT:
                print(f"skipping {name}: its id is longer than {normalize.ID_LIMIT} characters",
                      file=sys.stderr)
                skipped.add(calendar["id"])
                continue
            # A calendar past the budget is skipped, like a broken feed, so
            # one hostile source costs its own events and not the sync. The
            # primary calendar comes first, so it is counted first.
            try:
                raw = client.events(calendar["id"], time_min, time_max)
            except budget.TooManyEvents as error:
                print(f"skipping {name}: {error}", file=sys.stderr)
                skipped.add(calendar["id"])
                continue
            except CalendarUnavailable as error:
                print(f"skipping {name}: {error}", file=sys.stderr)
                unavailable[calendar["id"]] = error
                continue
            calendar_seen = set(seen)
            fresh = _drop_duplicates(raw, calendar_seen)
            within = None
            if len(fetched) + len(fresh) <= budget.MAX_EVENTS:
                within = _rows_within_budget(fresh, calendar, local_tz, window, len(rows), row_bytes)
            if within is None:
                print(f"skipping {name}: the sync would hold more than "
                      f"{budget.MAX_EVENTS} events, {budget.MAX_ROWS} rows or "
                      f"{budget.MAX_ROW_BYTES // (1024 * 1024)} MB", file=sys.stderr)
                skipped.add(calendar["id"])
                continue
            calendar_rows, calendar_bytes = within
            seen = calendar_seen
            synced_routes[original_id] = calendar["id"]
            fetched.extend(fresh)
            rows.extend(calendar_rows)
            row_bytes += calendar_bytes

        if unavailable and len(unavailable) == len(calendars):
            raise next(iter(unavailable.values()))
        if calendars and not synced_routes:
            # Every calendar was left out: an empty file would empty the
            # panel. Keep the last one and fail the unit instead.
            raise _EverythingSkipped("every calendar was skipped; the last events file stays")
        source = client.SOURCE_NAME + "/" + ".".join(
            str(part) for part in client.version()
        )
    except SyncError as error:
        print(f"sync failed: {error}", file=sys.stderr)
        # A sign-in hint does not help when the calendars were left out.
        hint = None if isinstance(error, _EverythingSkipped) else client.auth_hint(cfg)
        if hint:
            print(hint, file=sys.stderr)
        if isinstance(error, (_EverythingSkipped, budget.TookTooLong)):
            return EXIT_WILL_NOT_RECOVER
        return EXIT_SYNC_FAILED

    rows = config_module.drop_excluded_events(rows, cfg)
    rows.sort(key=normalize.row_order)
    # The panel offers edits only for these. Only when the user turned
    # writing on and the backend can write; otherwise the key is absent.
    writable = []
    if cfg.get("write") and getattr(client, "can_write", False):
        offered = set()
        for c in calendars:
            calendar_id = c["id"]
            original_id = c.get("originalId", calendar_id)
            if (not c.get("writable") or calendar_id in unavailable or calendar_id in skipped
                    or original_id in offered
                    or synced_routes.get(original_id, calendar_id) != calendar_id):
                continue
            offered.add(original_id)
            entry = {"id": c["id"], "name": normalize.clip(c["name"], normalize.NAME_LIMIT), "color": c["color"]}
            if c.get("googleAccount"):
                entry["googleAccount"] = c["googleAccount"]
            # What the form offers that this calendar cannot store.
            if c.get("lacks"):
                entry["lacks"] = list(c["lacks"])
            writable.append(entry)
    # Only for the event form, so only when writing is on.
    guests = []
    if writable:
        guests = suggestions.guest_suggestions(fetched, [c.get("originalId", c["id"]) for c in calendars])
    doc = contract.build_document(rows, now.isoformat(), source, writable, guests,
                                  getattr(client, "failed_accounts", None))

    problems = contract.validate(doc)
    if problems:
        for problem in problems:
            print(f"refusing to write invalid document: {problem}", file=sys.stderr)
        return EXIT_WILL_NOT_RECOVER

    write_atomic(out_path, doc)
    print(f"wrote {len(rows)} rows from {len(calendars)} calendars to {out_path}")
    return EXIT_OK


def build_client(cfg, local_tz=None):
    """The calendar source named by the config."""
    backend = str(cfg.get("backend") or "gws").strip().lower()
    if backend == "gws":
        if cfg.get("googleAccounts"):
            return GwsAccounts(cfg["profile"], cfg["gwsPath"], cfg["googleAccounts"],
                               cfg.get("googlePrimaryEmail") or "")
        return Gws(cfg["profile"], binary=cfg["gwsPath"])
    if backend == "eds":
        return Eds(identity=cfg.get("identity", ""))
    if backend == "ics":
        return Ics(cfg.get("ics"), identity=cfg.get("identity", ""), local_tz=local_tz)
    if backend == "caldir":
        return Caldir(binary=cfg["caldirPath"], pull=bool(cfg.get("caldirPull")))
    if backend == "caldav":
        return Caldav(cfg.get("caldav"), identity=cfg.get("identity", ""), local_tz=local_tz)
    raise config_module.ConfigError(
        "unknown backend %r; expected \"gws\", \"eds\", \"ics\", \"caldir\" or \"caldav\"" % backend
    )


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="omarchy-calendar-sync",
        description="Sync your calendars into the Omarchy calendar widget file.",
    )
    parser.add_argument("--config", default=None, help="path to calendar-sync.json")
    parser.add_argument("--out", default=None, help="path to the contract file")
    args = parser.parse_args(argv)

    try:
        cfg = config_module.load(args.config)
    except config_module.ConfigError as error:
        print(f"config error: {error}", file=sys.stderr)
        return EXIT_BAD_CONFIG

    out_path = Path(args.out) if args.out else contract.CONTRACT_PATH
    now = datetime.now(timezone.utc)
    local_tz = resolve_local_timezone()

    try:
        client = build_client(cfg, local_tz)
    except config_module.ConfigError as error:
        print(f"config error: {error}", file=sys.stderr)
        return EXIT_BAD_CONFIG

    budget.cap_memory()
    try:
        with budget.deadline(budget.SYNC_SECONDS):
            return run(client, cfg, now, out_path, local_tz)
    except budget.TookTooLong as error:
        # Past the deadline in the write itself; the old file stays.
        print(f"sync failed: {error}", file=sys.stderr)
        return EXIT_WILL_NOT_RECOVER
    except MemoryError:
        print(f"sync failed: it needed more than {budget.MAX_MEMORY_BYTES // (1024 * 1024)} MB",
              file=sys.stderr)
        return EXIT_WILL_NOT_RECOVER


if __name__ == "__main__":
    sys.exit(main())
