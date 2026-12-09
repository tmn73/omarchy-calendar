import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
import unittest.mock
from datetime import datetime, timezone
from importlib.util import find_spec
from pathlib import Path
from unittest.mock import Mock

from omarchy_calendar_sync import budget, cli, config, google_setup, gws

GOOGLE_COMMAND = Path(__file__).resolve().parents[1] / "sync" / "omarchy-calendar-google"


class TestGoogleAccounts(unittest.TestCase):
    def test_shared_calendar_ids_route_reads_and_writes_to_the_selected_account(self):
        account = {"email": "work@example.com", "profile": "/work", "write": True}
        client = gws.GwsAccounts("/personal", "gws", [account])
        client.primary = Mock()
        work = Mock()
        client.additional["work%40example.com"] = (account, work)
        shared = {"id": "shared@example.com", "name": "Projects", "writable": True}
        client.primary.calendars.return_value = [shared]
        work.calendars.return_value = [shared]

        personal_calendar, work_calendar = config.select_calendars(
            client.calendars(), {"calendars": {"include": ["Projects"]}},
        )
        self.assertEqual(personal_calendar["id"], shared["id"])
        self.assertNotEqual(work_calendar["id"], shared["id"])
        self.assertIn(account["email"], work_calendar["name"])

        client.events(work_calendar["id"], "start", "end")
        client.get(work_calendar["id"], "event")
        client.create(work_calendar["id"], {"summary": "New"})
        client.update(work_calendar["id"], "event", {"summary": "Edited"})
        client.replace(work_calendar["id"], "event", {"summary": "Replaced"})
        client.delete(work_calendar["id"], "event")
        work.events.assert_called_once_with(shared["id"], "start", "end")
        work.get.assert_called_once_with(shared["id"], "event")
        work.create.assert_called_once_with(shared["id"], {"summary": "New"}, send_updates="none")
        work.update.assert_called_once_with(shared["id"], "event", {"summary": "Edited"}, send_updates="none")
        work.replace.assert_called_once_with(shared["id"], "event", {"summary": "Replaced"}, send_updates="none")
        work.delete.assert_called_once_with(shared["id"], "event", send_updates="none")
        self.assertEqual(len(client.primary.method_calls), 1)
        with self.assertRaises(gws.GwsNotFound):
            client.delete("gws:unknown:shared@example.com", "event")

        account["write"] = False
        with self.assertRaisesRegex(gws.GwsError, "Writing is turned off for this Google account"):
            client.delete(work_calendar["id"], "another-event")
        work.delete.assert_called_once()
        client.get(work_calendar["id"], "another-event")
        work.get.assert_called_with(shared["id"], "another-event")

        work.calendars.side_effect = gws.GwsAuthError("expired")
        self.assertEqual(client.calendars(), [shared])

        work.calendars.side_effect = None
        client.primary.calendars.return_value = []
        exclude = {"calendars": {"exclude": [work_calendar["name"]]}}
        self.assertEqual(config.select_calendars(client.calendars(), exclude), [])

    def test_overall_deadline_stops_before_listing_another_account(self):
        account = {"email": "work@example.com", "profile": "/work"}
        client = gws.GwsAccounts("/personal", "gws", [account])
        client.primary = Mock()
        work = Mock()
        client.additional["work%40example.com"] = (account, work)
        client.primary.calendars.side_effect = budget.TookTooLong("deadline")
        with self.assertRaises(budget.TookTooLong):
            client.calendars()
        work.calendars.assert_not_called()

    def test_sync_keeps_healthy_calendars_when_one_calendar_cannot_list_events(self):
        account = {"email": "work@example.com", "profile": "/work", "write": True}
        client = gws.GwsAccounts("/personal", "gws", [account])
        client.primary = Mock()
        work = Mock()
        client.additional["work%40example.com"] = (account, work)
        client.primary.version.return_value = (0, 22, 5)
        client.primary.auth_hint.return_value = ""
        client.primary.calendars.return_value = [
            {"id": "personal", "name": "Personal", "color": "#123456", "writable": True},
        ]
        work.calendars.return_value = [
            {"id": "work", "name": "Work", "color": "#123456", "writable": True},
        ]
        client.primary.events.return_value = [{
            "id": "event", "summary": "Personal event",
            "start": {"date": "2026-08-10"}, "end": {"date": "2026-08-11"},
        }]
        work.events.side_effect = gws.GwsAuthError("403: forbidden")
        now = datetime(2026, 8, 10, tzinfo=timezone.utc)
        cfg = {**config.DEFAULTS, "write": True}

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "events.json"
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_OK)
            snapshot = out.read_bytes()
            doc = json.loads(snapshot)
            self.assertEqual([event["title"] for event in doc["events"]], ["Personal event"])
            self.assertEqual([cal["id"] for cal in doc["writableCalendars"]], ["personal"])

            client.primary.events.side_effect = gws.GwsAuthError("403: forbidden")
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_SYNC_FAILED)
            self.assertEqual(out.read_bytes(), snapshot)

            work.calendars.side_effect = gws.GwsAuthError("401: expired")
            cfg["calendars"] = {"include": ["Work"]}
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_SYNC_FAILED)
            self.assertEqual(out.read_bytes(), snapshot)

    def test_sync_names_an_account_it_could_not_read_in_the_events_file(self):
        account = {"email": "work@example.com", "profile": "/work"}
        client = gws.GwsAccounts("/personal", "gws", [account], "me@example.com")
        client.primary = Mock()
        work = Mock()
        client.additional["work%40example.com"] = (account, work)
        client.primary.version.return_value = (0, 22, 5)
        client.primary.auth_hint.return_value = ""
        client.primary.calendars.return_value = [
            {"id": "personal", "name": "Personal", "color": "#123456", "writable": False},
        ]
        client.primary.events.return_value = []
        work.events.return_value = []
        work.calendars.side_effect = gws.GwsAuthError("401: expired")
        now = datetime(2026, 8, 10, tzinfo=timezone.utc)

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "events.json"
            self.assertEqual(cli.run(client, dict(config.DEFAULTS), now, out, timezone.utc), cli.EXIT_OK)
            doc = json.loads(out.read_text())
            self.assertEqual(doc["failedAccounts"], [{"email": "work@example.com", "primary": False}])

            work.calendars.side_effect = None
            work.calendars.return_value = [
                {"id": "work", "name": "Work", "color": "#123456", "writable": False},
            ]
            client.primary.calendars.side_effect = gws.GwsAuthError("401: expired")
            self.assertEqual(cli.run(client, dict(config.DEFAULTS), now, out, timezone.utc), cli.EXIT_OK)
            doc = json.loads(out.read_text())
            self.assertEqual(doc["failedAccounts"], [{"email": "me@example.com", "primary": True}])

            client.primary.calendars.side_effect = None
            self.assertEqual(cli.run(client, dict(config.DEFAULTS), now, out, timezone.utc), cli.EXIT_OK)
            self.assertNotIn("failedAccounts", json.loads(out.read_text()))

    def test_added_account_write_errors_suggest_reconnecting_that_account(self):
        client = gws.Gws("/work", http=Mock(), isolated=True)
        client._access_token = "test"
        for code, message in ((401, "Invalid credentials"), (403, "insufficient authentication scopes")):
            with self.subTest(code=code):
                client._http.return_value = (code, json.dumps({"error": {"code": code, "message": message}}))
                with self.assertRaisesRegex(gws.GwsSignInError, "Reconnect this Google account"):
                    client.delete("work@example.com", "event")
        client._http.return_value = (403, json.dumps({"error": {"code": 403, "message": "Forbidden"}}))
        with self.assertRaisesRegex(gws.GwsAuthError, "403: Forbidden"):
            client.delete("work@example.com", "event")

    def test_sync_prefers_full_access_to_a_shared_google_calendar_and_can_fall_back(self):
        account = {"email": "work@example.com", "profile": "/work", "write": True}
        client = gws.GwsAccounts("/personal", "gws", [account])
        client.primary = Mock()
        work = Mock()
        client.additional["work%40example.com"] = (account, work)
        client.primary.version.return_value = (0, 22, 5)
        shared = {"id": "shared", "name": "Projects", "color": "#123456"}
        client.primary.calendars.return_value = [
            {**shared, "accessRole": "reader", "writable": False, "googleAccount": "personal@example.com"},
        ]
        work.calendars.return_value = [{**shared, "accessRole": "owner", "writable": True}]
        event = {
            "id": "event", "iCalUID": "event@example.com", "summary": "Shared project",
            "start": {"date": "2026-08-10"}, "end": {"date": "2026-08-11"},
            "hangoutLink": "https://meet.google.com/abc-defg-hij",
        }
        client.primary.events.return_value = [{**event, "summary": "Busy"}]
        work.events.return_value = [event]
        now = datetime(2026, 8, 10, tzinfo=timezone.utc)
        cfg = {**config.DEFAULTS, "write": True}

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "events.json"
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_OK)
            doc = json.loads(out.read_text())
            saved, = doc["events"]
            self.assertEqual(saved["calendarId"], doc["writableCalendars"][0]["id"])
            self.assertEqual(saved["googleAccount"], "work@example.com")
            self.assertEqual(doc["writableCalendars"][0]["googleAccount"], "work@example.com")
            client.primary.events.assert_not_called()

            cfg["write"] = False
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_OK)
            saved, = json.loads(out.read_text())["events"]
            self.assertEqual(saved["title"], "Shared project")
            client.primary.events.assert_not_called()

            work.events.side_effect = gws.GwsApiError("temporarily unavailable")
            self.assertEqual(cli.run(client, cfg, now, out, timezone.utc), cli.EXIT_OK)
            saved, = json.loads(out.read_text())["events"]
            self.assertEqual(saved["title"], "Busy")
            self.assertEqual(saved["calendarId"], shared["id"])
            self.assertEqual(saved["googleAccount"], "personal@example.com")


class TestGoogleSignIn(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.profile = self.root / ".config/gws-omarchy-calendar"
        self.profile.mkdir(parents=True)
        (self.profile / "client_secret.json").write_text("original client")
        (self.profile / "credentials.enc").write_text("original credentials")
        self.config_path = self.root / ".config/omarchy/calendar-sync.json"
        self.config_path.parent.mkdir(parents=True)
        fake_gws = self.root / "gws"
        fake_gws.write_text("""#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path

env = os.environ
profile = Path(env["GOOGLE_WORKSPACE_CLI_CONFIG_DIR"])
args = sys.argv[1:]
if profile.name == "gws-omarchy-calendar":
    assert args == ["auth", "status"]
    if env.get("TEST_WAIT_FOR_SETUP"):
        root = Path.home()
        (root / "checking-primary").touch()
        deadline = time.monotonic() + 5
        while not (root / "setup-finished").exists():
            if time.monotonic() >= deadline:
                raise SystemExit(1)
            time.sleep(0.02)
    print(json.dumps({"user": env.get("TEST_PRIMARY_USER", "original@example.com")}))
else:
    assert env["GOOGLE_WORKSPACE_CLI_KEYRING_BACKEND"] == "file"
    assert "GOOGLE_WORKSPACE_CLI_TOKEN" not in env
    assert (profile / "client_secret.json").read_text() == "original client"
    if args[:2] == ["auth", "login"]:
        assert args[2] == "--scopes"
        (profile / "credentials.enc").write_text(args[3])
        print("https://accounts.google.com/o/oauth2/auth?redirect_uri=http://localhost:1234",
              file=sys.stderr, flush=True)
        if env.get("TEST_LOGIN_WAITS"):
            # Like the npm launcher: the real binary runs as a child.
            import subprocess
            child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            (Path.home() / "gws.pid").write_text("%d %d" % (os.getpid(), child.pid))
            time.sleep(60)
    elif args == ["auth", "status"]:
        scopes = (profile / "credentials.enc").read_text().split(",")
        if env.get("TEST_MISSING_SCOPES"):
            scopes = []
        print(json.dumps({"user": env["TEST_GOOGLE_USER"], "scopes": scopes}))
    elif args == ["calendar", "calendarList", "list"]:
        print(json.dumps({"items": [{"id": env["TEST_GOOGLE_USER"], "primary": True}]}))
    else:
        raise AssertionError(args)
""")
        fake_gws.chmod(0o700)
        systemctl = self.root / "systemctl"
        systemctl.write_text('#!/bin/sh\nprintf "%s\n" "$*" >> "$HOME/sync-requests"\n')
        systemctl.chmod(0o700)
        self.config_path.write_text(json.dumps({
            "profile": str(self.profile), "gwsPath": str(fake_gws), "write": True,
            "window": {"futureDays": 20}, "customKey": "keep",
        }))
        self.env = {
            **os.environ, "HOME": str(self.root), "PATH": f"{self.root}:{os.environ['PATH']}",
            "TEST_GOOGLE_USER": "work@example.com", "GOOGLE_WORKSPACE_CLI_TOKEN": "wrong-account",
        }

    def command(self, action, expected=0, **env):
        result = subprocess.run(
            [GOOGLE_COMMAND, action], env={**self.env, **env},
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return [json.loads(line) for line in result.stdout.splitlines()]

    def test_add_and_reconnect_keep_the_original_sign_in_and_config(self):
        self.assertTrue(self.command("status")[0]["available"])
        url, connected = self.command("add")
        self.assertTrue(url["url"].startswith("https://accounts.google.com/"))
        self.assertEqual(connected, {"result": "added", "email": "work@example.com", "syncing": True})
        initial = json.loads(self.config_path.read_text())
        account, = initial["googleAccounts"]
        self.assertTrue(account["write"])
        self.assertTrue(Path(account["profile"]).is_dir())
        self.assertEqual(self.command("status")[0], {
            "available": True, "primary": "original@example.com", "accounts": ["work@example.com"],
        })

        self.assertEqual(self.command("add")[-1]["result"], "reconnected")
        self.assertFalse(Path(account["profile"]).exists())
        self.assertEqual(self.command("add", TEST_GOOGLE_USER="original@example.com")[-1]["result"], "existing")
        current = json.loads(self.config_path.read_text())
        self.assertEqual(len(current["googleAccounts"]), 1)
        self.assertEqual(current["window"], {"futureDays": 20})
        self.assertEqual(current["customKey"], "keep")
        self.assertEqual((self.profile / "credentials.enc").read_text(), "original credentials")
        self.assertEqual(len((self.root / "sync-requests").read_text().splitlines()), 2)

    def test_missing_calendar_permissions_leave_config_and_credentials_alone(self):
        before = self.config_path.read_bytes()
        replies = self.command("add", expected=1, TEST_MISSING_SCOPES="1")
        self.assertIn("Calendar access was not granted", replies[-1]["error"])
        self.assertEqual(self.config_path.read_bytes(), before)
        self.assertEqual(list((self.profile / "accounts").glob("account-*")), [])
        self.assertFalse((self.root / "sync-requests").exists())

    def test_add_can_create_the_config_when_the_original_profile_uses_defaults(self):
        self.config_path.unlink()
        self.assertTrue(self.command("status")[0]["available"])
        self.assertEqual(self.command("add")[-1]["result"], "added")
        account, = json.loads(self.config_path.read_text())["googleAccounts"]
        self.assertFalse(account["write"])
        self.assertEqual(self.command("status")[0]["accounts"], ["work@example.com"])

    def test_add_updates_the_target_of_a_managed_config_symlink(self):
        target = self.root / "managed-calendar.json"
        self.config_path.rename(target)
        self.config_path.symlink_to(target)
        self.assertEqual(self.command("add")[-1]["result"], "added")
        self.assertTrue(self.config_path.is_symlink())
        self.assertEqual(json.loads(target.read_text())["googleAccounts"][0]["email"], "work@example.com")

    def test_primary_identity_is_verified_even_with_a_cached_address(self):
        original = json.loads(self.config_path.read_text())
        original["googlePrimaryEmail"] = "original@example.com"
        self.config_path.write_text(json.dumps(original))
        self.assertEqual(
            self.command("status", TEST_PRIMARY_USER="work@example.com")[-1]["primary"], "work@example.com",
        )
        self.assertEqual(self.command("add", TEST_PRIMARY_USER="work@example.com")[-1]["result"], "existing")
        self.assertEqual(
            self.command("add", TEST_PRIMARY_USER="work@example.com", TEST_GOOGLE_USER="original@example.com")[-1],
            {"result": "added", "email": "original@example.com", "syncing": True},
        )
        self.assertEqual(json.loads(self.config_path.read_text())["googlePrimaryEmail"], "work@example.com")

    def test_inconclusive_primary_verification_does_not_add_a_duplicate(self):
        current = json.loads(self.config_path.read_text())
        current["googlePrimaryEmail"] = "work@example.com"
        self.config_path.write_text(json.dumps(current))
        before = self.config_path.read_bytes()
        reply = self.command("add", expected=1, TEST_PRIMARY_USER="")[-1]
        self.assertIn("Could not verify the original", reply["error"])
        self.assertEqual(self.config_path.read_bytes(), before)

    def test_selecting_the_original_account_reconciles_an_existing_duplicate(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        previous, = json.loads(self.config_path.read_text())["googleAccounts"]
        reply = self.command("add", TEST_PRIMARY_USER="work@example.com")[-1]
        self.assertEqual(reply["result"], "existing")
        current = json.loads(self.config_path.read_text())
        self.assertEqual(current["googlePrimaryEmail"], "work@example.com")
        self.assertEqual(current["googleAccounts"], [])
        self.assertFalse(Path(previous["profile"]).exists())

    def leftover_profiles(self):
        accounts = self.profile / "accounts"
        orphan, unmarked = accounts / "account-orphaned", accounts / "account-personal"
        for path in (orphan, unmarked):
            path.mkdir(parents=True)
            (path / "credentials.enc").touch()
        (orphan / google_setup.PROFILE_MARKER).touch()
        return orphan, unmarked

    def remove(self, email, expected=0):
        result = subprocess.run(
            [GOOGLE_COMMAND, "remove"], input=email + "\n", env=self.env,
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return json.loads(result.stdout.splitlines()[-1])

    def test_removing_an_account_deletes_its_entry_and_its_profile(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        profile = Path(json.loads(self.config_path.read_text())["googleAccounts"][0]["profile"])
        _orphan, unmarked = self.leftover_profiles()

        self.assertEqual(self.remove("Work@Example.com"),
                         {"result": "removed", "email": "Work@Example.com", "syncing": True})
        cfg = json.loads(self.config_path.read_text())
        self.assertEqual(cfg["googleAccounts"], [])
        self.assertEqual(cfg["customKey"], "keep")
        self.assertFalse(profile.exists())
        self.assertTrue(unmarked.is_dir())
        self.assertEqual((self.profile / "credentials.enc").read_text(), "original credentials")
        self.assertEqual(self.command("status")[0]["accounts"], [])

    def test_the_original_account_and_unknown_addresses_cannot_be_removed(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        before = self.config_path.read_bytes()
        for email in ("original@example.com", "nobody@example.com"):
            self.assertIn("not an added Google account", self.remove(email, expected=1)["error"])
        self.assertIn("on stdin", self.remove("", expected=1)["error"])
        self.assertEqual(self.config_path.read_bytes(), before)

    def test_removing_during_a_sign_in_changes_nothing(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        before = self.config_path.read_bytes()
        with google_setup.sign_in_lock(self.profile):
            self.assertIn("already in progress", self.remove("work@example.com", expected=1)["error"])
        self.assertEqual(self.config_path.read_bytes(), before)

    def test_opening_settings_deletes_nothing(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        cfg = json.loads(self.config_path.read_text())
        added = Path(cfg["googleAccounts"][0]["profile"])
        orphan, _unmarked = self.leftover_profiles()
        cfg["googleAccounts"] = []
        self.config_path.write_text(json.dumps(cfg))
        self.command("status")
        self.assertTrue(added.is_dir())
        self.assertTrue(orphan.is_dir())

    def test_adding_an_account_deletes_a_profile_left_by_a_killed_sign_in(self):
        orphan, unmarked = self.leftover_profiles()
        self.assertEqual(self.command("add")[-1]["result"], "added")
        self.assertFalse(orphan.exists())
        self.assertTrue(unmarked.is_dir())

    def test_a_killed_sign_in_does_not_leave_gws_listening(self):
        helper = subprocess.Popen(
            [GOOGLE_COMMAND, "add"], env={**self.env, "TEST_LOGIN_WAITS": "1"},
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        self.addCleanup(helper.wait)
        self.addCleanup(helper.kill)
        self.assertIn("url", json.loads(helper.stdout.readline()))
        pid_file = self.root / "gws.pid"
        for _ in range(250):
            if pid_file.exists() and len(pid_file.read_text().split()) == 2:
                break
            time.sleep(0.02)
        pids = [int(pid) for pid in pid_file.read_text().split()]
        helper.kill()
        helper.wait()

        def running(pid):
            try:
                state = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0]
            except (FileNotFoundError, ProcessLookupError):
                return False
            return state != "Z"

        for _ in range(250):
            if not any(running(pid) for pid in pids):
                break
            time.sleep(0.02)
        left = [pid for pid in pids if running(pid)]
        for pid in left:
            os.kill(pid, 9)
        self.assertEqual(left, [], "gws or its child outlived the sign-in helper")

    def test_remove_gives_up_on_a_held_config_lock_and_can_be_cancelled(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        before = self.config_path.read_bytes()
        with config.locked_path(self.config_path):
            began = time.monotonic()
            with unittest.mock.patch.object(google_setup, "LOCK_SECONDS", 0.3), \
                    unittest.mock.patch.object(config, "CONFIG_PATH", self.config_path), \
                    unittest.mock.patch.dict(os.environ, {"HOME": str(self.root)}):
                with self.assertRaisesRegex(config.ConfigError, "another program"):
                    google_setup.remove_account("work@example.com")
            self.assertLess(time.monotonic() - began, 5)

            helper = subprocess.Popen(
                [GOOGLE_COMMAND, "remove"], env=self.env, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
            )
            self.addCleanup(helper.kill)
            helper.stdin.write("work@example.com\n")
            helper.stdin.close()
            time.sleep(0.5)
            helper.terminate()
            self.assertEqual(helper.wait(timeout=3), 1)
            self.assertIn("cancelled", helper.stdout.read())
        self.assertEqual(self.config_path.read_bytes(), before)
        lock = self.config_path.with_name(self.config_path.name + ".lock")
        self.assertEqual(lock.stat().st_mode & 0o777, 0o600)

    def test_a_deadline_in_the_primary_check_ends_the_run(self):
        cfg = config.load(self.config_path)
        with unittest.mock.patch.object(google_setup.Gws, "auth_status",
                                        side_effect=budget.TookTooLong("gave up")):
            with self.assertRaises(budget.TookTooLong):
                google_setup.verified_primary_email(cfg, self.profile)

    def test_the_browser_opened_by_setup_gets_its_own_memory_limits(self):
        with unittest.mock.patch.dict(os.environ, {"WAYLAND_DISPLAY": "wayland-test"}), \
                unittest.mock.patch.object(google_setup.subprocess, "Popen") as popen:
            google_setup.open_browser("https://accounts.google.com/o/oauth2/auth?x=1")
        self.assertIs(popen.call_args.kwargs["preexec_fn"], budget.uncap_memory)

    def test_remove_still_answers_removed_when_the_folder_stays(self):
        self.assertEqual(self.command("add")[-1]["result"], "added")
        profile = Path(json.loads(self.config_path.read_text())["googleAccounts"][0]["profile"])
        (profile / google_setup.PROFILE_MARKER).unlink()
        reply = self.remove("work@example.com")
        self.assertEqual(reply["result"], "removed")
        self.assertIn("Delete that folder by hand", reply["warning"])
        self.assertTrue(profile.is_dir())
        self.assertEqual(json.loads(self.config_path.read_text())["googleAccounts"], [])
        self.assertEqual(len((self.root / "sync-requests").read_text().splitlines()), 2)

    def test_a_missing_gws_is_named_in_the_error(self):
        cfg = json.loads(self.config_path.read_text())
        cfg["gwsPath"] = str(self.root / "no-such-gws")
        self.config_path.write_text(json.dumps(cfg))
        self.assertIn("No such file or directory", self.command("add", expected=1)[-1]["error"])

    def test_a_cancelled_sign_in_with_a_dead_supervisor_leaves_no_gws(self):
        helper = subprocess.Popen(
            [GOOGLE_COMMAND, "add"], env={**self.env, "TEST_LOGIN_WAITS": "1"},
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        self.addCleanup(helper.wait)
        self.addCleanup(helper.kill)
        self.assertIn("url", json.loads(helper.stdout.readline()))
        pid_file = self.root / "gws.pid"
        for _ in range(250):
            if pid_file.exists() and len(pid_file.read_text().split()) == 2:
                break
            time.sleep(0.02)
        pids = [int(pid) for pid in pid_file.read_text().split()]
        supervisor = int(Path(f"/proc/{pids[0]}/stat").read_text().rsplit(")", 1)[1].split()[1])
        os.kill(supervisor, 9)
        time.sleep(0.2)
        helper.terminate()
        self.assertEqual(helper.wait(timeout=5), 1)

        def running(pid):
            try:
                state = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0]
            except (FileNotFoundError, ProcessLookupError):
                return False
            return state != "Z"

        for _ in range(250):
            if not any(running(pid) for pid in pids):
                break
            time.sleep(0.02)
        left = [pid for pid in pids if running(pid)]
        for pid in left:
            os.kill(pid, 9)
        self.assertEqual(left, [], "gws or its child outlived a cancelled sign-in")

    def test_the_sign_in_lock_is_owner_only(self):
        with google_setup.sign_in_lock(self.profile):
            pass
        self.assertEqual((self.profile / "accounts/.sign-in.lock").stat().st_mode & 0o777, 0o600)

    def test_the_sign_in_command_caps_its_heap(self):
        with unittest.mock.patch.object(google_setup.budget, "cap_memory") as cap, \
                unittest.mock.patch.object(google_setup, "send_status"):
            self.assertEqual(google_setup.main(["status"]), 0)
        cap.assert_called_once_with()

    def test_retiring_accounts_preserves_any_active_or_custom_profile(self):
        accounts = self.profile / "accounts"
        promoted = accounts / "account-aaaaaaaa"
        retained = accounts / "account-bbbbbbbb"
        custom = self.root / "account-cccccccc"
        retired = accounts / "account-dddddddd"
        unmarked = accounts / "account-personal"
        for path in (promoted, retained, custom, retired, unmarked):
            path.mkdir(parents=True)
            (path / "credentials.enc").touch()
            if path != unmarked:
                (path / google_setup.PROFILE_MARKER).touch()

        previous = [{"profile": str(path)} for path in (promoted, retained, custom, retired, unmarked)]
        google_setup.retire_profiles(previous, [{"profile": str(retained)}], promoted, self.profile)
        self.assertFalse(retired.exists())
        for path in (promoted, retained, custom, unmarked):
            self.assertTrue((path / "credentials.enc").exists())

    def test_reconnecting_retires_a_managed_profile_in_a_symlinked_accounts_directory(self):
        managed = self.root / "managed-profiles"
        managed.mkdir()
        (self.profile / "accounts").symlink_to(managed, target_is_directory=True)
        self.assertEqual(self.command("add")[-1]["result"], "added")
        first, = json.loads(self.config_path.read_text())["googleAccounts"]
        self.assertEqual(self.command("add")[-1]["result"], "reconnected")
        self.assertFalse(Path(first["profile"]).exists())
        self.assertEqual(len(list(managed.glob("account-*"))), 1)

    def test_add_does_not_overwrite_an_original_account_changed_by_setup(self):
        before = json.loads(self.config_path.read_text())
        before["googlePrimaryEmail"] = "original@example.com"
        self.config_path.write_text(json.dumps(before))
        with subprocess.Popen(
            [GOOGLE_COMMAND, "add"], env={**self.env, "TEST_WAIT_FOR_SETUP": "1"},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            deadline = time.monotonic() + 5
            while not (self.root / "checking-primary").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((self.root / "checking-primary").exists())
            with config.locked_path(self.config_path) as path:
                updated = {**before, "googlePrimaryEmail": "work@example.com"}
                cli.write_atomic(path, updated)
                (self.root / "setup-finished").touch()
            stdout, stderr = process.communicate(timeout=10)
            self.assertEqual(process.returncode, 1, stdout + stderr)
            self.assertIn("Calendar setup changed during sign-in", json.loads(stdout.splitlines()[-1])["error"])
        self.assertEqual(json.loads(self.config_path.read_text()), updated)
        self.assertEqual(list((self.profile / "accounts").glob("account-*")), [])

    @unittest.skipUnless(shutil.which("script") and find_spec("icalendar"), "needs script and iCalendar")
    def test_ics_setup_keeps_a_google_account_added_while_testing_the_feed(self):
        source = GOOGLE_COMMAND.parent
        sync = self.root / "sync"
        sync.mkdir()
        shutil.copy(source / "setup", sync)
        shutil.copytree(source / "systemd", sync / "systemd")
        (sync / "omarchy_calendar_sync").symlink_to(source / "omarchy_calendar_sync")
        validator = sync / "omarchy-calendar-sync"
        validator.write_text("""#!/usr/bin/env python3
import time
from pathlib import Path

home = Path.home()
(home / "validating").touch()
deadline = time.monotonic() + 10
while not (home / "validated").exists():
    if time.monotonic() >= deadline:
        raise SystemExit(1)
    time.sleep(0.02)
""")
        validator.chmod(0o700)
        with subprocess.Popen(
            ["script", "-qec", f"{sync / 'setup'} --ics", "/dev/null"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            env=self.env, text=True,
        ) as wizard:
            wizard.stdin.write("https://example.com/calendar.ics\n\n\n")
            wizard.stdin.flush()
            try:
                deadline = time.monotonic() + 5
                while not (self.root / "validating").exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue((self.root / "validating").exists())
                self.assertEqual(self.command("add")[-1]["result"], "added")
            finally:
                (self.root / "validated").touch()
                output, _ = wizard.communicate(timeout=15)
            self.assertEqual(wizard.returncode, 0, output)

        current = json.loads(self.config_path.read_text())
        self.assertEqual(current["backend"], "ics")
        self.assertEqual(current["googleAccounts"][0]["email"], "work@example.com")


if __name__ == "__main__":
    unittest.main()
