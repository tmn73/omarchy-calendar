"""Reuse the configured Google OAuth client to connect another account."""

import argparse
import contextlib
import errno
import fcntl
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

from . import budget, cli, config
from .errors import SyncError
from .gws import Gws, READ_SCOPE, WRITE_SCOPE

SIGN_IN_SECONDS = 300
# For the gws calls that check an account: each one also has the 60 s
# helper timeout, and the whole check stops here.
CHECK_SECONDS = 120
# Remove and the end of Add wait this long for the configuration file.
LOCK_SECONDS = 10
SYNC_UNIT = "omarchy-calendar-sync.service"
PROFILE_MARKER = ".omarchy-calendar-profile"


class SignInError(Exception):
    """A message to show in Calendar settings."""


def emit(**reply):
    print(json.dumps(reply), flush=True)


def oauth_url(line):
    url = line.strip()
    if not url.startswith("https://accounts.google.com/o/oauth2/") or any(c.isspace() for c in url):
        return ""
    parts = urlsplit(url)
    if parts.path in ("/o/oauth2/auth", "/o/oauth2/v2/auth") and parts.query:
        return url
    return ""


def cancel(_signum, _frame):
    raise KeyboardInterrupt


@contextlib.contextmanager
def on_cancel(handler):
    previous = {sig: signal.signal(sig, handler) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        yield
    finally:
        for sig, old_handler in previous.items():
            signal.signal(sig, old_handler)


# Runs gws auth login in its own process group and kills the whole group if
# this helper dies first, even by SIGKILL. gws can be an npm launcher that
# starts the real binary as its child, so a death signal on gws alone would
# leave that child and its loopback listener running.
SUPERVISOR = """
import ctypes, os, signal, subprocess, sys

def stop(*_):
    os.killpg(0, signal.SIGKILL)

signal.signal(signal.SIGTERM, stop)
ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG
if os.getppid() != int(sys.argv[1]):
    stop()
try:
    sys.exit(subprocess.call(sys.argv[2:]))
except OSError as error:
    print(error, flush=True)
    sys.exit(127)
"""


def login(client, scopes, on_url, on_output=None):
    """Relay the sign-in URL as soon as gws starts its loopback listener."""
    # The supervisor would hide a missing gws behind an exit code.
    binary = shutil.which(client.binary)
    if binary is None:
        raise FileNotFoundError(errno.ENOENT, os.strerror(errno.ENOENT), client.binary)
    command = [binary, "auth", "login", "--scopes", ",".join(scopes)]
    with budget.deadline(SIGN_IN_SECONDS), subprocess.Popen(
        [sys.executable, "-I", "-c", SUPERVISOR, str(os.getpid()), *command],
        env=client.environment(), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, errors="replace", start_new_session=True,
        preexec_fn=budget.uncap_memory,
    ) as process:
        finished = False
        try:
            for line in process.stdout:
                if on_output:
                    on_output(line)
                url = oauth_url(line)
                if url:
                    on_url(url)
            code = process.wait()
            finished = True
            return code
        finally:
            # Even with the supervisor dead, gws can be left in its group.
            # The leader is not reaped yet here, so the group id is still ours.
            if not finished:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)


def open_browser(url):
    if os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY"):
        with contextlib.suppress(OSError):
            # The browser may start from here: it gets its own memory limits.
            subprocess.Popen(
                ["xdg-open", url], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, start_new_session=True, preexec_fn=budget.uncap_memory,
            )


def setup_profile(cfg):
    if str(cfg["backend"]).strip().lower() != "gws":
        return None
    profile = Path(str(cfg["profile"])).expanduser().resolve()
    return profile if (profile / "client_secret.json").is_file() else None


def send_status():
    cfg = config.load()
    profile = setup_profile(cfg)
    primary = cfg["googlePrimaryEmail"]

    def status(email):
        emit(available=profile is not None, primary=email,
             accounts=[account["email"] for account in without_primary(cfg["googleAccounts"], email)])

    status(primary)
    if profile:
        verified = verified_primary_email(cfg, profile)
        if verified and verified != primary:
            status(verified)


def account_email(auth):
    email = auth.get("user") if isinstance(auth, dict) else None
    return email.strip() if isinstance(email, str) and "@" in email else ""


def verified_primary_email(cfg, profile):
    try:
        return account_email(Gws(profile, binary=cfg["gwsPath"]).auth_status())
    except budget.TookTooLong:
        # A deadline is a SyncError too. It must end the run, not read as an
        # account that could not be verified.
        raise
    except (SyncError, OSError):
        return ""


def without_primary(accounts, email):
    """Keep accounts other than the one using the primary profile."""
    key = email.casefold()
    return [
        account for account in accounts
        if not isinstance(account, dict) or str(account.get("email", "")).casefold() != key
    ]


def retire_profiles(previous, kept, primary, former_primary=None):
    """Delete only unreferenced profiles created under a managed Google profile."""
    def profile_paths(entries):
        return [
            Path(entry["profile"]).expanduser() for entry in entries
            if isinstance(entry, dict) and isinstance(entry.get("profile"), str)
        ]

    try:
        primary_path = Path(primary).expanduser().resolve()
        roots = {(primary_path / "accounts").resolve()}
        if former_primary:
            roots.add((Path(former_primary).expanduser() / "accounts").resolve())
        retained = [primary_path, *(path.resolve() for path in profile_paths(kept))]
        retired = profile_paths(previous)
    except (OSError, RuntimeError, TypeError, ValueError):
        # The configuration is saved. An unresolved path must not be removed.
        return
    for path in retired:
        with contextlib.suppress(OSError, RuntimeError, ValueError):
            if (not path.is_absolute() or not path.name.startswith("account-")
                    or path.parent.resolve() not in roots or path.is_symlink()):
                continue
            marker = path / PROFILE_MARKER
            if marker.is_symlink() or not marker.is_file():
                continue
            resolved = path.resolve()
            if any(resolved == used or resolved in used.parents for used in retained):
                continue
            shutil.rmtree(path, ignore_errors=True)


def sweep_profiles(base_profile):
    """Delete the account profiles that the configuration no longer names,
    such as a sign-in killed before it cleaned up. Add and Remove call it,
    under the sign-in lock, so no sign-in is in progress."""
    cfg = config.load()
    if setup_profile(cfg) != base_profile:
        return
    root = base_profile / "accounts"
    try:
        found = [{"profile": str(path)} for path in root.iterdir() if path.name.startswith("account-")]
    except OSError:
        return
    retire_profiles(found, cfg["googleAccounts"], base_profile)


@contextlib.contextmanager
def sign_in_lock(base_profile):
    """Setup and Settings take this lock for a sign-in. Never waits."""
    profiles = base_profile / "accounts"
    profiles.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(profiles / ".sign-in.lock", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "a") as lock:
        os.fchmod(fd, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SignInError("A Google sign-in is already in progress.") from None
        yield profiles


def profile_revision(profile):
    """Detect a concurrent manual gws login while the identity is checked."""
    revision = []
    for name in ("client_secret.json", "credentials.enc", "credentials.json"):
        try:
            state = (profile / name).stat()
        except FileNotFoundError:
            continue
        revision.append((name, state.st_ino, state.st_mtime_ns, state.st_size))
    return revision


def request_sync():
    try:
        return subprocess.run(
            ["systemctl", "--user", "restart", "--no-block", SYNC_UNIT],
            capture_output=True, timeout=5, check=False,
        ).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def add_account():
    cfg = config.load()
    base_profile = setup_profile(cfg)
    if base_profile is None:
        raise SignInError("Run Google Calendar setup first.")

    with sign_in_lock(base_profile) as profiles:
        sweep_profiles(base_profile)
        connect(cfg, base_profile, profiles)


def remove_account(email):
    """Take an added account out of the configuration and delete its
    profile, with its credentials. The original account is not in the list,
    so it cannot be removed here."""
    cfg = config.load()
    base_profile = setup_profile(cfg)
    if base_profile is None:
        raise SignInError("Run Google Calendar setup first.")
    key = email.casefold()
    # Signals are ignored only once the lock is held: the wait for it can be
    # cancelled, but once the configuration changes, the reply and the sync
    # request go out whatever happens.
    with sign_in_lock(base_profile), config.locked_path(timeout=LOCK_SECONDS) as path, \
            on_cancel(signal.SIG_IGN):
        left = remove_entry(path, email, key, base_profile)
        sweep_profiles(base_profile)
        reply = {"result": "removed", "email": email, "syncing": request_sync()}
        if left:
            reply["warning"] = "Could not delete its sign-in in %s. Delete that folder by hand." % left[0]
        emit(**reply)


def remove_entry(path, email, key, base_profile):
    """Call it with the configuration lock held, as path. Returns the
    profiles of the removed account that are still on disk."""
    raw = config.read(path)
    previous = config.with_defaults(raw)["googleAccounts"]
    removed = [account for account in previous
               if isinstance(account, dict) and str(account.get("email", "")).casefold() == key]
    if not removed:
        raise SignInError("%s is not an added Google account." % email)
    kept = [account for account in previous if not any(account is gone for gone in removed)]
    raw["googleAccounts"] = kept
    cli.write_atomic(path, raw)
    retire_profiles(previous, kept, base_profile)
    return [account["profile"] for account in removed
            if isinstance(account.get("profile"), str) and Path(account["profile"]).expanduser().exists()]


def read_email():
    """The address comes on stdin: an argument would show it to every user
    on the machine through ps."""
    email = sys.stdin.readline(320).strip()
    if "@" not in email or any(c.isspace() for c in email):
        raise SignInError("Send the account's address on stdin.")
    return email


def connect(cfg, base_profile, profiles):
    scopes = [READ_SCOPE, WRITE_SCOPE] if cfg["write"] else [READ_SCOPE]
    profile = Path(tempfile.mkdtemp(prefix="account-", dir=profiles))
    saved = False
    try:
        (profile / PROFILE_MARKER).touch(mode=0o600, exist_ok=False)
        secret = profile / "client_secret.json"
        shutil.copyfile(base_profile / secret.name, secret)
        secret.chmod(0o600)
        client = Gws(profile, binary=cfg["gwsPath"], isolated=True)
        if login(client, scopes, lambda url: emit(url=url)) != 0:
            raise SignInError("Google sign-in did not complete. Try again in the browser.")

        # The deadline ends before record_account: past this point an alarm
        # could delete a profile that the configuration already names.
        with budget.deadline(CHECK_SECONDS):
            auth = client.auth_status()
            if not set(scopes).issubset(auth.get("scopes") or []):
                raise SignInError("Calendar access was not granted. Try again and tick the calendar permissions.")
            email = account_email(auth)
            if not email or not client.calendars():
                raise SignInError("Google did not return an account with calendars.")

            revision = profile_revision(base_profile)
            primary = verified_primary_email(cfg, base_profile)
        # The wait for the configuration can be cancelled. Once it is held,
        # keep cancellation from deleting a profile the config points to.
        with config.locked_path(timeout=LOCK_SECONDS) as path, on_cancel(signal.SIG_IGN):
            result, changed = record_account(path, cfg, base_profile, revision, primary, email, profile)
            saved = result != "existing"
            reply = {"result": result, "email": email}
            if changed:
                reply["syncing"] = request_sync()
            emit(**reply)
    finally:
        if not saved:
            shutil.rmtree(profile, ignore_errors=True)


def record_account(path, cfg, base_profile, revision, primary, email, profile):
    """Call it with the configuration lock held, as path."""
    raw = config.read(path)
    current = config.with_defaults(raw)
    if (setup_profile(current) != base_profile or profile_revision(base_profile) != revision
            or any(current[key] != cfg[key] for key in ("write", "gwsPath", "googlePrimaryEmail"))):
        raise SignInError("Calendar setup changed during sign-in. Try adding the account again.")

    known_primary = current["googlePrimaryEmail"]
    if not primary and known_primary.casefold() == email.casefold():
        raise SignInError("Could not verify the original Google account. Try again or reconnect it with sync/setup.")
    previous_accounts = current["googleAccounts"]
    accounts = without_primary(previous_accounts, primary)
    if primary.casefold() == email.casefold():
        changed = accounts != previous_accounts
        if changed or primary != known_primary:
            raw.update(googleAccounts=accounts, googlePrimaryEmail=primary)
            cli.write_atomic(path, raw)
            retire_profiles(previous_accounts, accounts, base_profile)
        return "existing", changed

    previous = next((a for a in accounts if a["email"].casefold() == email.casefold()), None)
    entry = {"email": email, "profile": str(profile), "write": bool(cfg["write"])}
    if previous:
        accounts[accounts.index(previous)] = entry
    else:
        accounts.append(entry)
    raw.update(googleAccounts=accounts, googlePrimaryEmail=primary or known_primary)
    cli.write_atomic(path, raw)
    retire_profiles(previous_accounts, accounts, base_profile)
    return ("reconnected" if previous else "added"), True


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("status")
    commands.add_parser("add")
    commands.add_parser("remove")
    initial = commands.add_parser("login")
    initial.add_argument("gws")
    initial.add_argument("profile")
    initial.add_argument("scopes")
    args = parser.parse_args(argv)
    budget.cap_memory()
    try:
        with on_cancel(cancel):
            if args.action == "login":
                return login(Gws(args.profile, binary=args.gws), args.scopes.split(","),
                             open_browser, lambda line: print(line, end="", flush=True))
            if args.action == "status":
                with budget.deadline(CHECK_SECONDS):
                    send_status()
            elif args.action == "remove":
                remove_account(read_email())
            else:
                add_account()
        return 0
    except KeyboardInterrupt:
        message = "Google sign-in cancelled."
    except budget.TookTooLong:
        message = "Google sign-in timed out. Try again."
    except MemoryError:
        message = "Google sign-in needed more than %d MB." % (budget.MAX_MEMORY_BYTES // (1024 * 1024))
    except (SignInError, SyncError, config.ConfigError, OSError, ValueError) as error:
        message = str(error)
    if args.action == "login":
        print(message, file=sys.stderr)
    else:
        emit(error=message)
    return 1
