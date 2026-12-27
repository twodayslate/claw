import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.error import HTTPError


ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("testflight_notes", ROOT / "scripts/CI/testflight_notes.py")
notes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notes)


def run(number, sha, run_attempt=1, **kwargs):
    return dict(id=number, run_number=number, workflow_id=1, head_sha=sha,
                run_attempt=run_attempt, status="completed",
                event="push", head_branch=notes.RELEASE_BRANCH, **kwargs)


def publish_job(conclusion="success", upload="success", *, completed="2026-12-26T12:00:00Z", attempt=1):
    return {"name": "Publish to TestFlight", "conclusion": conclusion, "run_attempt": attempt, "steps": [
        {"name": "Upload app to TestFlight", "conclusion": upload, "completed_at": completed},
        {"name": "Add build to External testing", "conclusion": conclusion},
    ]}


class FakeAPI(notes.GitHubAPI):
    """Use real pagination with deterministic API responses, without a token."""
    def __init__(self, runs, jobs):
        self.runs = runs
        self.jobs = jobs
        self.calls = []

    def get(self, path, **params):
        self.calls.append((path, params))
        if path.endswith("/runs"):
            key, items = "workflow_runs", self.runs
        elif path.endswith("/jobs"):
            key, items = "jobs", self.jobs[int(path.split("/")[-2])]
        else:
            return next(item for item in self.runs if item["id"] == int(path.split("/")[-1]))
        start = (params["page"] - 1) * params["per_page"]
        return {key: items[start:start + params["per_page"]]}


class HistoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        previous = Path.cwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, previous)
        self.git("init", "-q", "--initial-branch=main")
        self.git("config", "user.name", "Release Tests")
        self.git("config", "user.email", "release-tests@example.invalid")
        self.base = self.commit("Previously published\n\nAlready shipped description.")
        self.head = self.commit("Canceled build\n\nInclude this description, too.")
        self.current = run(10, self.head)

    def git(self, *args):
        return subprocess.check_output(["git", *args], text=True, encoding="utf-8", stderr=subprocess.PIPE)

    def commit(self, message):
        self.git("-c", "commit.gpgsign=false", "commit", "--allow-empty", "-qm", message)
        return self.git("rev-parse", "HEAD").strip()

    def test_skipped_canceled_and_failed_uploads_do_not_advance_baseline(self):
        runs = [run(number, self.head) for number in range(11, 1, -1)]
        runs[0]["event"] = "pull_request"
        runs[2]["event"] = "pull_request"
        runs[3]["head_branch"] = "feature"
        runs[4]["event"] = "schedule"
        runs[5]["head_sha"] = "0" * 40  # A missing revision with no upload.
        runs[-1]["head_sha"] = self.base
        api = FakeAPI(runs, {
            6: [], 5: [publish_job("skipped", "skipped")],
            4: [publish_job("cancelled", "cancelled")],
            3: [publish_job("failure", "failure")],
            2: [publish_job()],
        })
        self.assertEqual(notes.last_published_commit(api, self.current, self.head), self.base)
        self.assertEqual([path for path, _ in api.calls if path.endswith("/jobs")], [
            "actions/runs/6/jobs", "actions/runs/5/jobs", "actions/runs/4/jobs", "actions/runs/3/jobs", "actions/runs/2/jobs",
        ])

    def test_successful_upload_counts_when_later_step_fails_or_is_canceled(self):
        for conclusion in ("failure", "cancelled", "success"):
            with self.subTest(conclusion=conclusion):
                api = FakeAPI([run(9, self.base, conclusion=conclusion)], {9: [publish_job(conclusion)]})
                self.assertEqual(notes.last_published_commit(api, self.current, self.head), self.base)

    def test_successful_manual_upload_counts_and_skipped_dispatch_does_not(self):
        manual = run(9, self.base)
        manual["event"] = "workflow_dispatch"
        skipped = run(10, self.head)
        skipped["event"] = "workflow_dispatch"
        api = FakeAPI([skipped, manual], {10: [publish_job("skipped", "skipped")], 9: [publish_job()]})
        self.assertEqual(notes.last_published_commit(api, run(11, self.head), self.head), self.base)

    def test_manual_current_run_includes_failed_push(self):
        current = run(10, self.head)
        current["event"] = "workflow_dispatch"
        api = FakeAPI([current, run(9, self.head), run(8, self.base)],
                      {9: [publish_job("failure", "failure")], 8: [publish_job()]})
        with patch.dict(os.environ, {
            "GITHUB_REPOSITORY": "owner/repo", "GITHUB_RUN_ID": "10", "GITHUB_TOKEN": "test",
            "GITHUB_API_URL": "https://api.github.com", "GITHUB_SERVER_URL": "https://github.com",
            "GITHUB_OUTPUT": str(self.root / "output"), "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
        }), patch.object(notes, "GitHubAPI", return_value=api):
            notes.main()
        full = (self.root / "results/testflight-release-notes/all-commits.txt").read_text()
        self.assertIn("Canceled build", full)
        self.assertNotIn("Previously published", full)
        self.assertIn("Include this description, too.", full)
        self.assertIn("https://github.com/owner/repo/actions/runs/10", (self.root / "output").read_text())

    def test_runs_jobs_and_previous_attempts_are_paginated(self):
        # 100 non-publishing runs and 100 jobs from an unsuccessful retry must
        # not conceal the upload in an earlier attempt on each second page.
        runs = [run(number, self.head) for number in range(200, 100, -1)] + [run(9, self.base)]
        for run_info in runs[:-1]:
            run_info["event"] = "pull_request"
        api = FakeAPI(runs, {9: [publish_job("failure", "skipped")] * 100 + [publish_job()]})
        self.assertEqual(notes.last_published_commit(api, self.current, self.head), self.base)
        self.assertIn(("actions/workflows/1/runs", {"per_page": 100, "page": 2}), api.calls)
        self.assertIn(("actions/runs/9/jobs", {"per_page": 100, "page": 2, "filter": "all"}), api.calls)

    def test_older_run_retried_last_includes_changes_missing_from_that_upload(self):
        current = self.commit("Final change")
        older = run(8, self.base, run_attempt=3)
        newer = run(9, self.head)
        # Run 9's cleanup finished last, but run 8 uploaded more recently.
        newer["updated_at"] = "2026-12-26T16:00:00Z"
        older["updated_at"] = "2026-12-26T15:00:00Z"
        jobs = {9: [publish_job(completed="2026-12-26T13:00:00Z")],
                8: [publish_job(completed="2026-12-26T12:00:00Z"),
                    publish_job("failure", completed="2026-12-26T14:00:00Z", attempt=2),
                    publish_job("failure", "failure", attempt=3)]}
        api = FakeAPI([newer, older], jobs)
        base = notes.last_published_commit(api, run(10, current), current)
        self.assertEqual(base, self.base)
        full = notes.commit_notes(base, current)
        self.assertIn("Canceled build", full)
        self.assertIn("Final change", full)

    def test_latest_divergent_upload_excludes_only_its_reachable_history(self):
        self.git("checkout", "-qb", "hotfix", self.base)
        hotfix = self.commit("Released hotfix")
        self.git("checkout", "-q", "main")
        current = self.commit("Final change")
        api = FakeAPI([run(9, self.head), run(8, hotfix)], {
            9: [publish_job()], 8: [publish_job(completed="2026-12-26T14:00:00Z")],
        })
        base = notes.last_published_commit(api, run(10, current), current)
        self.assertEqual(base, hotfix)
        full = notes.commit_notes(base, current)
        self.assertIn("Canceled build", full)
        self.assertIn("Final change", full)
        self.assertNotIn("Previously published", full)
        self.assertNotIn("Released hotfix", full)

    def test_missing_latest_upload_stops_instead_of_falling_back(self):
        api = FakeAPI([run(9, "0" * 40), run(8, self.base)], {
            9: [publish_job(completed="2026-12-26T15:00:00Z")], 8: [publish_job()],
        })
        with self.assertRaisesRegex(RuntimeError, "Cannot resolve the last TestFlight upload"):
            notes.last_published_commit(api, self.current, self.head)
        # A missing, superseded upload has no bearing on the current range.
        api.jobs[8] = [publish_job(completed="2026-12-26T16:00:00Z")]
        self.assertEqual(notes.last_published_commit(api, self.current, self.head), self.base)

    def test_current_run_retry_counts_only_prior_attempts(self):
        current = run(10, self.head, run_attempt=2)
        api = FakeAPI([current, run(9, self.base)], {
            10: [publish_job(attempt=2), publish_job(attempt=1)],
            9: [publish_job(completed="2026-12-26T11:00:00Z")],
        })
        self.assertEqual(notes.last_published_commit(api, current, self.head), self.head)
        api.jobs[10] = [publish_job(attempt=2), publish_job("failure", "failure", attempt=1)]
        self.assertEqual(notes.last_published_commit(api, current, self.head), self.base)

    def test_republishing_older_revision_does_not_repeat_already_shipped_messages(self):
        api = FakeAPI([run(11, self.head)], {11: [publish_job()]})
        base = notes.last_published_commit(api, run(9, self.base, run_attempt=2), self.base)
        self.assertEqual(base, self.head)
        self.assertEqual(notes.commit_notes(base, self.base), "")

    def test_retry_on_later_page_wins_and_stale_runs_need_no_job_lookups(self):
        runs = [run(150, self.head)] + [run(n, self.head) for n in range(149, 50, -1)]
        for old in runs[1:]:
            old["updated_at"] = "2026-12-26T10:00:00Z"
        # A recent metadata change cannot revive an expired workflow.
        runs[1].update(created_at="2026-09-01T00:00:00Z", updated_at="2026-12-26T19:00:00Z")
        runs.append(run(50, self.base, run_attempt=2, created_at="2026-12-10T10:00:00Z"))
        api = FakeAPI(runs, {150: [publish_job()], 50: [publish_job(completed="2026-12-26T17:00:00Z")]})
        self.assertEqual(notes.last_published_commit(api, run(151, self.head), self.head), self.base)
        self.assertEqual(sum(path.endswith("/jobs") for path, _ in api.calls), 2)

    def test_missing_or_ambiguous_upload_time_stops_publication(self):
        api = FakeAPI([run(9, self.base)], {9: [publish_job(completed=None)]})
        with self.assertRaisesRegex(RuntimeError, "timestamp"):
            notes.last_published_commit(api, self.current, self.head)
        api = FakeAPI([run(9, self.base), run(8, self.head)], {8: [publish_job()], 9: [publish_job()]})
        with self.assertRaisesRegex(RuntimeError, "simultaneous"):
            notes.last_published_commit(api, self.current, self.head)

    def test_unrelated_successful_job_is_not_a_release(self):
        unrelated = publish_job()
        unrelated["name"] = "Build and Test"
        api = FakeAPI([run(9, self.base)], {9: [unrelated, {"name": "Publish to TestFlight"}]})
        self.assertIsNone(notes.last_published_commit(api, self.current, self.head))

    def test_range_includes_bodies_and_merged_branch_commits_but_excludes_published_history(self):
        self.git("checkout", "-qb", "feature", self.base)
        feature_message = "Feature subject\n\nFull feature body.\n\n- Preserve résumé 🧪\n- Literal $(echo example) and `text`"
        self.commit(feature_message)
        self.git("checkout", "-q", "main")
        self.git("-c", "commit.gpgsign=false", "merge", "--no-ff", "feature", "-m", "Merge feature\n\nMerge description")
        full = notes.commit_notes(self.base, "HEAD")
        self.assertNotIn("Previously published", full)
        self.assertIn("Canceled build\n\nInclude this description, too.", full)
        self.assertIn(feature_message, full)
        self.assertIn("Merge feature\n\nMerge description", full)
        self.assertLess(full.index("Feature subject"), full.index("Merge feature"))
        self.assertLess(full.index("Canceled build"), full.index("Merge feature"))
        self.assertEqual(full.count("Feature subject"), 1)

    def test_no_published_run_includes_all_history(self):
        api = FakeAPI([run(9, self.head)], {9: [publish_job("skipped", "skipped")]})
        base = notes.last_published_commit(api, self.current, self.head)
        self.assertIsNone(base)
        full = notes.commit_notes(base, self.head)
        self.assertIn("Previously published\n\nAlready shipped description.", full)
        self.assertIn("Canceled build\n\nInclude this description, too.", full)

    def test_api_failure_is_not_treated_as_missing_history(self):
        api = FakeAPI([], {})
        with patch.object(api, "get", side_effect=HTTPError("https://api.github.com", 403, "Forbidden", {}, None)):
            with self.assertRaises(HTTPError):
                notes.last_published_commit(api, self.current, self.head)

    def test_main_preserves_complete_artifact_and_writes_bounded_action_output(self):
        self.head = self.commit("Long description\n\n" + "Detailed change 🧪\n" * 500)
        api = FakeAPI([run(10, self.head), run(9, self.base)], {9: [publish_job()]})
        environment = {
            "GITHUB_REPOSITORY": "owner/repo", "GITHUB_RUN_ID": "10", "GITHUB_TOKEN": "test",
            "GITHUB_API_URL": "https://api.github.com", "GITHUB_SERVER_URL": "https://github.com",
            "GITHUB_OUTPUT": str(self.root / "output"), "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
        }
        with patch.dict(os.environ, environment), patch.object(notes, "GitHubAPI", return_value=api):
            notes.main()
        directory = self.root / "results/testflight-release-notes"
        full = (directory / "all-commits.txt").read_text()
        shortened = (directory / "testflight.txt").read_text().rstrip("\n")
        self.assertEqual(full, notes.commit_notes(self.base, self.head) + "\n")
        self.assertGreater(len(full), notes.NOTES_LIMIT)
        self.assertLessEqual(len(shortened.encode("utf-16-le")) // 2, notes.NOTES_LIMIT)
        self.assertIn("testflight-release-notes artifact", shortened)
        self.assertIn("Canceled build", shortened)
        self.assertIn("Long description", shortened)
        self.assertIn("https://github.com/owner/repo/actions/runs/10", shortened)
        output = (self.root / "output").read_text()
        first, value = output.split("\n", 1)
        delimiter = first.removeprefix("notes<<")
        self.assertEqual(value, f"{shortened}\n{delimiter}\n")
        self.assertIn(self.base, (self.root / "summary").read_text())

    def test_main_rejects_wrong_checkout_and_shallow_history(self):
        api = FakeAPI([self.current], {})
        for responses, message in ((["wrong"], "Checkout must match"), ([self.head, "true"], "fetch-depth: 0")):
            with self.subTest(message=message), patch.dict(os.environ, {
                "GITHUB_REPOSITORY": "owner/repo", "GITHUB_RUN_ID": "10",
                "GITHUB_TOKEN": "test", "GITHUB_API_URL": "https://api.github.com",
            }), patch.object(notes, "GitHubAPI", return_value=api), patch.object(notes, "git", side_effect=responses):
                with self.assertRaisesRegex(RuntimeError, message):
                    notes.main()

    def test_rebuilding_the_same_commit_does_not_repeat_old_notes(self):
        api = FakeAPI([self.current, run(9, self.head)], {9: [publish_job()]})
        with patch.dict(os.environ, {
            "GITHUB_REPOSITORY": "owner/repo", "GITHUB_RUN_ID": "10", "GITHUB_TOKEN": "test",
            "GITHUB_API_URL": "https://api.github.com", "GITHUB_SERVER_URL": "https://github.com",
            "GITHUB_OUTPUT": str(self.root / "output"), "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
        }), patch.object(notes, "GitHubAPI", return_value=api):
            notes.main()
        self.assertIn("No new commits", (self.root / "output").read_text())
        self.assertNotIn("Canceled build", (self.root / "output").read_text())


class FormattingTests(unittest.TestCase):
    def test_short_and_exact_limit_notes_preserve_messages(self):
        url = "https://github.com/run"
        for full in ("Subject\n\nBody with multiple\nlines.", "a" * 4000, "🧪" * 2000):
            result = notes.testflight_notes(full, url, "HEAD")
            self.assertTrue(result.startswith(full))
            self.assertLessEqual(notes.units(result), 4000)

    def test_over_limit_notes_keep_later_commits_and_valid_unicode(self):
        full = "🧪" * 4001
        with patch.object(notes, "git", return_value="abc1234 " + full + "\nabc4567 Final commit"):
            result = notes.testflight_notes(full, "https://github.com/run", "HEAD")
        self.assertLessEqual(len(result.encode("utf-16-le")) // 2, 4000)
        self.assertNotIn("\ufffd", result)
        self.assertIn("abc4567 Final commit", result)
        self.assertTrue(result.endswith("https://github.com/run"))

    def test_hashes_before_count_when_subjects_cannot_fit(self):
        url = "https://github.com/owner/app/actions/runs/123"
        for count, width in ((300, 8), (250, 16), (500, 7)):
            with self.subTest(count=count):
                hashes = [f"{i:07x}" for i in range(count)]
                hashes[-1] = "f" * width  # A longer unique abbreviation.
                subjects = "\n".join(f"{short} Long release subject 🧪" for short in hashes)
                with patch.object(notes, "git", return_value=subjects):
                    result = notes.testflight_notes("x" * 4001, url, "HEAD")
                body = result.split("\n\n", 1)[0]
                if count == 500:
                    self.assertTrue(body.startswith("500 commits."))
                else:
                    self.assertEqual(body.splitlines(), hashes)
                self.assertTrue(result.endswith(url))
                self.assertLessEqual(notes.units(result), notes.NOTES_LIMIT)

    def test_multiline_output_delimiter_cannot_collide_with_commit_body(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            with patch.object(notes.uuid, "uuid4") as uuid:
                uuid.side_effect = [SimpleNamespace(hex="collision"), SimpleNamespace(hex="unique")]
                notes.write_output(output, "Subject\n\ntestflight_notes_collision\nnotes=fake\n$(echo unchanged)")
            self.assertEqual(output.read_text(),
                             "notes<<testflight_notes_unique\nSubject\n\ntestflight_notes_collision\nnotes=fake\n"
                             "$(echo unchanged)\ntestflight_notes_unique\n")


if __name__ == "__main__":
    unittest.main()
