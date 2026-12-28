from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import testflight_build


class ReleaseNumberTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name) / "output"
        env = patch.dict(os.environ, GITHUB_OUTPUT=str(self.output), GITHUB_RUN_NUMBER="100",
                         GITHUB_RUN_ATTEMPT="2", APPSTORE_APP_ID="fixture")
        env.start()
        self.addCleanup(env.stop)
        clock = patch.object(testflight_build, "datetime")
        self.now = clock.start().now
        self.now.return_value = datetime(2027, 1, 1, tzinfo=timezone.utc)
        self.addCleanup(clock.stop)
        asc = patch.object(subprocess, "check_output")
        self.lookup = asc.start()
        self.addCleanup(asc.stop)

    def test_uses_utc_year_and_run_even_on_retry(self):
        for latest in (None, "1017", "2026.9999", "2027.99", "2027.99.1"):
            with self.subTest(latest=latest):
                self.lookup.return_value = json.dumps({"latestObservedBuildNumber": latest})
                testflight_build.main()
                self.now.assert_called_with(timezone.utc)
                self.assertEqual(self.output.read_text(), "build_number=2027.100\n")
                self.output.unlink()

    def test_duplicate_or_older_run_cannot_publish(self):
        for latest in ("2027.100", "2027.100.1", "2027.101", "2028", "invalid"):
            with self.subTest(latest=latest), self.assertRaises(SystemExit):
                self.lookup.return_value = json.dumps({"latestObservedBuildNumber": latest})
                testflight_build.main()
        self.assertFalse(self.output.exists())

    def test_failed_or_malformed_lookup_emits_nothing(self):
        self.lookup.side_effect = [subprocess.CalledProcessError(23, "asc"), "not-json", "{}"]
        for error in (subprocess.CalledProcessError, ValueError, KeyError):
            with self.assertRaises(error):
                testflight_build.main()
        self.assertFalse(self.output.exists())

    def test_invalid_run_cannot_publish(self):
        os.environ["GITHUB_RUN_NUMBER"] = "1.2"
        with self.assertRaises(SystemExit):
            testflight_build.main()
        self.lookup.assert_not_called()
        self.assertFalse(self.output.exists())
