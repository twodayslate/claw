#!/usr/bin/env python3
"""Collect commit messages since the last confirmed TestFlight upload."""

from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import subprocess
from urllib.parse import urlencode
from urllib.request import Request, urlopen
import uuid


RELEASE_BRANCH = "master"
NOTES_LIMIT = 4000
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


def commit_notes(base, head):
    revision = f"{base}..{head}" if base else head
    messages = git("log", "--reverse", "--topo-order", "--format=%B%x00", revision, "--")
    return "\n\n---\n\n".join(message.strip() for message in messages.split("\0") if message.strip())


def units(text):
    # The upload action counts UTF-16 code units.
    return len(text.encode("utf-16-le")) // 2


def testflight_notes(full_notes, run_url, revision):
    linked = full_notes + "\n\nBuild: " + run_url
    if units(linked) <= NOTES_LIMIT:
        return linked
    if units(full_notes) <= NOTES_LIMIT:
        return full_notes

    # Retain later commits even if an early commit has a very long body.
    suffix = "\n\n[Shortened for TestFlight. See the testflight-release-notes artifact.]\n" + run_url
    budget = NOTES_LIMIT - units(suffix)
    subjects = git("log", "--reverse", "--topo-order", "--abbrev=7", "--format=%h %s", revision, "--").strip()
    if units(subjects) > budget:
        lines = subjects.split("\n")
        hashes = [line.partition(" ")[0] for line in lines]
        per_line = (budget + 1) // len(lines) - 1
        # Git may extend an abbreviation to distinguish colliding prefixes.
        # Never shorten the ID itself when making space for an ellipsis.
        if per_line >= max(12, max(map(len, hashes)) + 4):
            subjects = "\n".join(
                line if units(line) <= per_line else
                line.encode("utf-16-le")[:2 * (per_line - 1)].decode("utf-16-le", errors="ignore") + "…"
                for line in lines
            )
        else:
            subjects = "\n".join(hashes)
            if units(subjects) > budget:
                subjects = f"{len(lines)} commits. The complete list is in the Actions run."
    return subjects + suffix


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
    full_notes = commit_notes(base, head)
    if base and not full_notes and not git("rev-list", "-1", f"{base}..{head}", "--").strip():
        # Rebuilding the same or an older revision introduces no commits.
        full_notes = "No new commits since the previous TestFlight upload."
    elif not full_notes:
        raise RuntimeError("No commit messages found for the TestFlight release.")
    run_url = f"{os.environ['GITHUB_SERVER_URL']}/{repository}/actions/runs/{run_id}"
    notes = testflight_notes(full_notes, run_url, f"{base}..{head}" if base else head)
    directory = Path("results/testflight-release-notes")
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "all-commits.txt").write_text(full_notes + "\n", encoding="utf-8")
    (directory / "testflight.txt").write_text(notes + "\n", encoding="utf-8")
    write_output(os.environ["GITHUB_OUTPUT"], notes)
    with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a", encoding="utf-8") as summary:
        summary.write("### TestFlight release notes\n\n")
        summary.write(f"Commit range: `{base or '(all available history)'}` → `{head}`.\n\n")
        summary.write("Full commit subjects and bodies are in the `testflight-release-notes` artifact when available.\n")
        if not notes.startswith(full_notes):
            summary.write("The TestFlight description was shortened to fit its 4,000-character limit.\n")
    print(f"Prepared TestFlight release notes from {base or 'the start of history'} to {head}.")


if __name__ == "__main__":
    main()
