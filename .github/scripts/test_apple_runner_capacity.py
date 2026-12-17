"""Offline fixtures; run with python3 -B -m unittest discover -s .github/scripts."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import apple_runner_capacity as capacity


class CapacityTest(unittest.TestCase):
    repo = "Asumiv/DearFriend"
    run_id = 50099374298
    attempt = 2
    sha = "89c2cefbcf935c4ff5f2ebf79d5c9d4740913c2e"
    name = "Apple ios preferred"
    run_path = f"repos/{repo}/actions/runs/{run_id}"
    jobs_path = f"{run_path}/attempts/{attempt}/jobs?per_page=100"
    checks_path = f"repos/{repo}/check-runs/154479874093/annotations?per_page=100"

    def setUp(self):
        # Observed job 154479874093. Only name/label are adapted to the new workflow.
        self.job = {
            "run_id": self.run_id, "run_attempt": self.attempt, "head_sha": self.sha,
            "name": f"build-ios / {self.name}", "status": "completed", "conclusion": "cancelled",
            "labels": ["macos-26"], "steps": [], "runner_id": 0, "runner_name": "",
            "check_run_url": f"https://api.github.com/repos/{self.repo}/check-runs/154479874093",
        }
        self.run = {"id": self.run_id, "run_attempt": self.attempt, "head_sha": self.sha,
                    "status": "in_progress", "conclusion": None}
        self.notes = [
            {"annotation_level": "failure", "path": ".github", "title": "",
             "message": "The job was not acquired by Runner of type hosted even after multiple attempts"},
            {"annotation_level": "notice", "path": ".github", "title": "",
             "message": "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."},
        ]
        self.page = {"total_count": 1, "jobs": [self.job]}
        self.answers = {self.jobs_path: self.page, self.checks_path: self.notes, self.run_path: self.run}

    def retry(self):
        return capacity.confirmed_capacity(self.repo, self.run_id, self.attempt, self.sha,
                                           self.name, self.answers.__getitem__)

    def test_confirmed_terminal_capacity(self):
        for conclusion in ("cancelled", "failure"):
            self.job["conclusion"] = conclusion
            self.assertTrue(self.retry())

    def test_queued_assigned_started_or_wrong_attempt_is_not_capacity(self):
        for key, val in [
            ("status", "queued"), ("status", "in_progress"), ("conclusion", "success"),
            ("conclusion", "skipped"), ("run_id", 10), ("run_attempt", 1), ("head_sha", "old"),
            ("runner_id", 25), ("runner_name", "GitHub Actions 1"), ("labels", ["macos-26-intel"]),
            ("steps", [{"name": "Set up job", "conclusion": "failure"}]),
            ("name", "build-ios / Apple macos preferred"), ("check_run_url", "https://example.org/foo"),
            ("check_run_url", "https://api.github.com/repos/other/repo/check-runs/123"),
        ]:
            with self.subTest(key=key, value=val), patch.dict(self.job, {key: val}):
                self.assertFalse(self.retry())

    def test_no_ambiguous_or_incomplete_job_lists(self):
        self.page["total_count"] = 2
        self.assertFalse(self.retry())
        self.page["jobs"].append(dict(self.job))
        self.assertFalse(self.retry())

    def test_manual_cancellation_and_generic_errors_never_retry(self):
        for notes in [[], self.notes[:1], self.notes[1:], self.notes + [
            {"annotation_level": "failure", "path": ".github", "title": "", "message": "Cancelled by user"}],
            [{**self.notes[0], "message": "Build failed"}, self.notes[1]],
            [{**self.notes[0], "path": "log.txt"}, self.notes[1]]]:
            with self.subTest(notes=notes), patch.dict(self.answers, {self.checks_path: notes}):
                self.assertFalse(self.retry())

    def test_overall_run_must_still_be_current_and_active(self):
        for update in [dict(run_attempt=3), dict(id=10), dict(head_sha="other"),
                       dict(status="completed", conclusion="cancelled"), dict(conclusion="cancelled")]:
            with self.subTest(update=update), patch.dict(self.run, update):
                self.assertFalse(self.retry())

    def test_api_error_fails_closed_in_workflow_output(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp, "output")
            env = {"GITHUB_OUTPUT": str(out), "GITHUB_RUN_ID": "1", "GITHUB_RUN_ATTEMPT": "1",
                   "GITHUB_REPOSITORY": self.repo, "GITHUB_SHA": self.sha, "APPLE_JOB_NAME": self.name}
            with patch.dict(os.environ, env), patch.object(
                capacity, "confirmed_capacity", side_effect=subprocess.CalledProcessError(1, "gh")
            ):
                capacity.main()
            self.assertEqual(out.read_text(encoding="utf-8"), "retry=false\n")


if __name__ == "__main__":
    unittest.main()
