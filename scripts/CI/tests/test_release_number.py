import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest


REPOSITORY = Path(__file__).resolve().parents[3]
WORKFLOW = REPOSITORY / ".github/workflows/testflight.yml"


class ReleaseNumberTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.output = self.root / "github-output"
        asc = self.root / "asc"
        asc.write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "print(os.environ['ASC_TEST_RESPONSE'])\n"
            "sys.exit(int(os.environ.get('ASC_TEST_STATUS', '0')))\n"
        )
        asc.chmod(0o700)
        self.environment = dict(
            os.environ, PATH=f"{self.root}:{os.environ['PATH']}",
            APPSTORE_APP_ID="1531645542", GITHUB_OUTPUT=str(self.output),
            GITHUB_SERVER_URL="https://github.com", GITHUB_REPOSITORY="twodayslate/claw",
            GITHUB_RUN_ID="123", ASC_TEST_RESPONSE="{}",
        )
        blocks = re.findall(r"(?m)^        run: \|\n((?:          [^\n]*\n|\n)+)", WORKFLOW.read_text())
        self.command = textwrap.dedent(next(block for block in blocks if "next-build-number" in block))

    def run_step(self, latest, status=0):
        self.environment["ASC_TEST_RESPONSE"] = json.dumps({"latestObservedBuildNumber": latest})
        self.environment["ASC_TEST_STATUS"] = str(status)
        return subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", self.command],
            cwd=REPOSITORY, env=self.environment, capture_output=True, text=True,
        )

    def test_next_number_exceeds_existing_and_in_flight_builds(self):
        for latest, expected in [(None, 1001), ("49", 1001), ("1001", 1002), ("2026.123", 2027), ("9998.99", 9999)]:
            with self.subTest(latest=latest):
                self.output.unlink(missing_ok=True)
                result = self.run_step(latest)
                self.assertEqual(result.returncode, 0, result.stderr)
                output = self.output.read_text()
                self.assertIn(f"build_number={expected}\n", output)
                self.assertNotIn("notes<<", output)  # A separate step reads the upload history.

    def test_api_failure_does_not_emit_a_number_even_with_parseable_output(self):
        result = self.run_step("49", status=23)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())

    def test_exhausted_build_number_range_stops_before_archive(self):
        result = self.run_step("9999")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("range exhausted", result.stdout)
        self.assertFalse(self.output.exists())

    def test_malformed_api_output_stops_before_archive(self):
        for response in ("not-json", "{}", '{"latestObservedBuildNumber": "invalid"}'):
            with self.subTest(response=response):
                self.environment["ASC_TEST_RESPONSE"] = response
                result = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", self.command],
                    cwd=REPOSITORY, env=self.environment, capture_output=True, text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
