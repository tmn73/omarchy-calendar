import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SYNC_DIR = Path(__file__).resolve().parents[1] / "sync"


class TestEntryPoints(unittest.TestCase):
    def test_compiled_modules_stay_out_of_the_plugin_folder(self):
        # The shell reloads the plugin on any change in its folder. A .pyc
        # written there by the first run after an update closed the panel and
        # killed a save halfway, after Google had the event.
        with tempfile.TemporaryDirectory() as tmp:
            plugin_sync = Path(tmp) / "plugin" / "sync"
            shutil.copytree(SYNC_DIR, plugin_sync, ignore=shutil.ignore_patterns("__pycache__"))
            cache = Path(tmp) / "cache"
            env = {**os.environ, "XDG_CACHE_HOME": str(cache), "HOME": tmp}
            env.pop("PYTHONDONTWRITEBYTECODE", None)
            env.pop("PYTHONPYCACHEPREFIX", None)

            subprocess.run([sys.executable, str(plugin_sync / "omarchy-calendar-event")],
                           input='{"action": "nope"}', env=env, capture_output=True, text=True, timeout=60)
            subprocess.run([sys.executable, str(plugin_sync / "omarchy-calendar-sync"), "--help"],
                           env=env, capture_output=True, text=True, timeout=60)

            self.assertEqual(list(plugin_sync.rglob("__pycache__")), [])
            self.assertTrue(any((cache / "omarchy-calendar").rglob("event_cli*.pyc")))
            self.assertTrue(any((cache / "omarchy-calendar").rglob("cli*.pyc")))


    def test_scripts_run_the_system_python(self):
        # pacman installs python-icalendar for /usr/bin/python3. With mise or
        # pyenv, another python3 comes first on PATH and cannot import it.
        python_scripts = [f for f in sorted(SYNC_DIR.iterdir())
                          if f.is_file() and f.read_text(errors="ignore").startswith("#!")
                          and "python" in f.read_text(errors="ignore").splitlines()[0]]
        self.assertTrue(python_scripts)
        for script in python_scripts:
            with self.subTest(script=script.name):
                self.assertEqual(script.read_text().splitlines()[0], "#!/usr/bin/python3")

    def test_setup_runs_the_system_python(self):
        setup = (SYNC_DIR / "setup").read_text()
        code = [line for line in setup.splitlines() if not line.lstrip().startswith("#")]
        named = [line for line in code if re.search(r"\bpython3\b", line)]
        self.assertEqual(named, ["PYTHON=/usr/bin/python3"])

    def _load_sync_wrapper(self):
        import importlib.machinery
        import importlib.util

        path = SYNC_DIR / "omarchy-calendar-sync"
        loader = importlib.machinery.SourceFileLoader("omarchy_calendar_sync_wrapper", str(path))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod

    def test_sync_wrapper_retries_transient_failure_then_succeeds(self):
        mod = self._load_sync_wrapper()
        outcomes = iter([1, 1, 0])
        sleeps = []
        rc = mod.run_with_retry(runner=lambda: next(outcomes), max_attempts=3, sleep_fn=sleeps.append)
        self.assertEqual(rc, 0)
        self.assertEqual(sleeps, [3, 6])

    def test_sync_wrapper_does_not_retry_bad_config(self):
        mod = self._load_sync_wrapper()
        calls = []
        sleeps = []

        def runner():
            calls.append(1)
            return 2

        rc = mod.run_with_retry(runner=runner, max_attempts=3, sleep_fn=sleeps.append)
        self.assertEqual(rc, 2)
        self.assertEqual(len(calls), 1)
        self.assertEqual(sleeps, [])

    def test_sync_wrapper_returns_failure_after_exhausting_retries(self):
        mod = self._load_sync_wrapper()
        sleeps = []
        rc = mod.run_with_retry(runner=lambda: 1, max_attempts=3, sleep_fn=sleeps.append)
        self.assertEqual(rc, 1)
        self.assertEqual(sleeps, [3, 6])

    def test_sync_wrapper_does_not_retry_what_will_not_recover(self):
        mod = self._load_sync_wrapper()
        sleeps = []
        self.assertEqual(mod.run_with_retry(runner=lambda: 3, sleep_fn=sleeps.append), 3)
        self.assertEqual(sleeps, [])

    def test_sync_wrapper_starts_no_try_that_systemd_would_cut(self):
        mod = self._load_sync_wrapper()
        sleeps = []
        times = iter([0, 60])
        rc = mod.run_with_retry(runner=lambda: 1, sleep_fn=sleeps.append, clock=lambda: next(times))
        self.assertEqual(rc, 1)
        self.assertEqual(sleeps, [])


if __name__ == "__main__":
    unittest.main()
