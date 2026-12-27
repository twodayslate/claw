#!/usr/bin/env python3
"""List commit IDs since the last confirmed TestFlight upload."""

from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import re
import subprocess
from urllib.parse import urlencode
from urllib.request import Request, urlopen
import uuid


RELEASE_BRANCH = "master"
NOTES_LIMIT = 4000
INTRO = "Bug fixes and improvements."
PUBLISH_JOB = "Publish to TestFlight"
UPLOAD_STEP = "Upload app to TestFlight"


class GitHubAPI:
    def __init__(self, repository, token, api_url="https://api.github.com"):
        self.base_url = f"{api_url.rstrip('/')}/repos/{repository}"
        self.token = token

    def get(self, path, **params):
        url = f"{self.base_url}/{path}"
        if params:
            url += "?" + urlencode(params)
        request = Request(url, headers={
            "Authorization": f"Bearer {self.token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        })
        # An API failure must stop publication rather than guess the baseline.
        with urlopen(request, timeout=30) as response:
            return json.load(response)

    def items(self, path, key, **params):
        page = 1
        while True:
            items = self.get(path, per_page=100, page=page, **params)[key]
            yield from items
            if len(items) < 100:
                return
            page += 1


def git(*args):
    return subprocess.check_output(["git", *args], text=True, encoding="utf-8")


def release_commit(run):
    if run["event"] in {"push", "workflow_dispatch"} and run["head_branch"] == RELEASE_BRANCH:
        return run["head_sha"]
    return None


def timestamp(value):
    # GitHub reports UTC. Python 3.9 requires an explicit offset for Z.
    if not value or not value.endswith("Z"):
        raise RuntimeError("Missing or invalid Actions timestamp.")
    return datetime.fromisoformat(value[:-1] + "+00:00")


def last_published_commit(api, current_run, head):
    latest = None
    commits = set()
    # A rerun retains its original position in the run list. Check every
    # page, including earlier attempts of the run now preparing its notes.
    runs = api.items(
        f"actions/workflows/{current_run['workflow_id']}/runs", "workflow_runs"
    )
    for run in runs:
        commit = release_commit(run)
        same_run = run["id"] == current_run["id"]
        if not commit or (same_run and current_run["run_attempt"] == 1):
            continue
        # A completed run last updated before a known upload cannot beat it.
        # This avoids fetching the individual jobs of the entire history.
        if (latest and run.get("status") == "completed" and run.get("updated_at")
                and timestamp(run["updated_at"]) < latest):
            continue
        # Log retention can also update old runs. Even a last-day retry
        # (30 days) plus a full workflow lifetime (35 days) cannot win here.
        # https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs
        # https://docs.github.com/en/actions/reference/limits
        if latest and run.get("created_at") and timestamp(run["created_at"]) + timedelta(days=65) < latest:
            continue
        jobs = api.items(f"actions/runs/{run['id']}/jobs", "jobs", filter="all")
        for job in jobs:
            if job["name"] != PUBLISH_JOB:
                continue
            if same_run and job["run_attempt"] >= current_run["run_attempt"]:
                continue
            for step in job.get("steps", []):
                if step["name"] != UPLOAD_STEP or step["conclusion"] != "success":
                    continue
                # Later steps (including cleanup) may fail or finish out of order.
                finished = timestamp(step.get("completed_at"))
                if latest is None or finished > latest:
                    latest = finished
                    commits = {commit}
                elif finished == latest:
                    commits.add(commit)
    if len(commits) > 1:
        raise RuntimeError("Cannot order simultaneous TestFlight uploads of different commits.")
    base = next(iter(commits), None)
    if base:
        # Select by upload time first. A divergent build can still share
        # commits with HEAD. Never fall back to an older build on Git errors.
        try:
            git("rev-list", "--max-count=1", f"{base}..{head}", "--")
        except subprocess.CalledProcessError as error:
            raise RuntimeError(f"Cannot resolve the last TestFlight upload range {base}..{head}.") from error
    return base


def release_notes(base, head):
    """Return the complete ID list and the bounded What to Test text."""
    revision = f"{base}..{head}" if base else head
    prefix = INTRO + "\n\n"
    # All text is ASCII, so each character occupies one UTF-16 code unit.
    budget = NOTES_LIMIT - len(prefix)
    for width in range(7, 3, -1):
        # Let Git extend ambiguous prefixes even when space is tight.
        ids = git("rev-list", "--reverse", "--topo-order", "--abbrev-commit",
                  f"--abbrev={width}", revision, "--").splitlines()
        if not ids:
            return [], INTRO
        if not all(re.fullmatch(r"[0-9a-f]{4,64}", value) for value in ids):
            raise RuntimeError("Unexpected commit ID in TestFlight history.")
        listing = "\n".join(ids)
        if len(listing) <= budget:
            return ids, prefix + listing

    # An exceptional backlog can exceed the limit even at Git's minimum
    # width. Keep the newest complete IDs and save the entire list in CI.
    remaining = len(listing)
    first = 0
    while remaining > budget:
        remaining -= len(ids[first]) + 1
        first += 1
    return ids, prefix + "\n".join(ids[first:])


def write_output(path, notes):
    delimiter = f"testflight_notes_{uuid.uuid4().hex}"
    while delimiter in notes.splitlines():
        delimiter = f"testflight_notes_{uuid.uuid4().hex}"
    with Path(path).open("a", encoding="utf-8") as output:
        output.write(f"notes<<{delimiter}\n{notes}\n{delimiter}\n")


def main():
    repository = os.environ["GITHUB_REPOSITORY"]
    run_id = os.environ["GITHUB_RUN_ID"]
    api = GitHubAPI(repository, os.environ["GITHUB_TOKEN"], os.environ["GITHUB_API_URL"])
    current_run = api.get(f"actions/runs/{run_id}")
    head = git("rev-parse", "HEAD").strip()
    if head != release_commit(current_run):
        raise RuntimeError("Checkout must match the workflow run's commit.")
    if git("rev-parse", "--is-shallow-repository").strip() != "false":
        raise RuntimeError("TestFlight release notes require checkout with fetch-depth: 0.")

    base = last_published_commit(api, current_run, head)
    ids, notes = release_notes(base, head)
    if not ids and not base:
        raise RuntimeError("No commits found for the TestFlight release.")
    directory = Path("results/testflight-release-notes")
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "all-commits.txt").write_text("".join(f"{value}\n" for value in ids), encoding="utf-8")
    (directory / "testflight.txt").write_text(notes + "\n", encoding="utf-8")
    write_output(os.environ["GITHUB_OUTPUT"], notes)
    with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a", encoding="utf-8") as summary:
        summary.write("### TestFlight release notes\n\n")
        summary.write(f"Commit range: `{base or '(all available history)'}` → `{head}`.\n\n")
        shown = len(notes.splitlines()[2:])
        summary.write(f"What to Test lists {shown} of {len(ids)} commit IDs.\n")
        if shown < len(ids):
            summary.write("Only the newest complete IDs fit. The full list is in "
                          "`testflight-release-notes/all-commits.txt` when artifact storage is available.\n")
    print(f"Prepared TestFlight release notes from {base or 'the start of history'} to {head}.")


if __name__ == "__main__":
    main()
