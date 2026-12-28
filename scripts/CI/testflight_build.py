"""Choose the release workflow's UTC year.run number and guard against stale uploads."""

from datetime import datetime, timezone
import json
import os
import re
import subprocess


def main():
    run = os.environ["GITHUB_RUN_NUMBER"]
    if not re.fullmatch(r"[1-9][0-9]*", run):
        raise SystemExit("Invalid GITHUB_RUN_NUMBER")
    number = f"{datetime.now(timezone.utc).year}.{run}"

    # Check processed and in-flight builds, but never substitute a different run number.
    response = subprocess.check_output([
        "asc", "builds", "next-build-number", "--app", os.environ["APPSTORE_APP_ID"],
        "--platform", "IOS", "--output", "json",
    ])
    latest = json.loads(response)["latestObservedBuildNumber"]
    if latest is not None:
        if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", latest):
            raise SystemExit("Invalid build number from App Store Connect")
        if tuple(map(int, number.split("."))) <= tuple(map(int, latest.split("."))):
            raise SystemExit(f"Build {number} does not exceed {latest}. Start a new TestFlight workflow run.")

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"build_number={number}", file=output)


if __name__ == "__main__":
    main()
