"""Detect GitHub's confirmed, pre-start Apple Silicon capacity failure. Read only."""

import json
import os
import re
import subprocess
import sys


# Both annotations came from GitHub on a job which never obtained a runner.
# Do not retry unfamiliar messages, even if they mention "capacity".
EXPECTED = {
    ("failure", "The job was not acquired by Runner of type hosted even after multiple attempts"),
    ("notice", "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."),
}


def github_get(path):
    response = subprocess.run(
        ["gh", "api", "--hostname", "github.com", "--method", "GET", path],
        check=True, capture_output=True, text=True, encoding="utf-8", timeout=25,
    )
    return json.loads(response.stdout)


def confirmed_capacity(repo, run_id, attempt, sha, job_name, get=github_get):
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo) or not job_name.strip():
        return False
    run_path = f"repos/{repo}/actions/runs/{run_id}"
    jobs_page = get(f"{run_path}/attempts/{attempt}/jobs?per_page=100")
    jobs = jobs_page["jobs"]
    # Refuse truncated, missing or ambiguous results rather than guessing.
    if len(jobs) != jobs_page["total_count"]:
        return False
    matches = [j for j in jobs if j["name"].rsplit(" / ", 1)[-1] == job_name]
    if len(matches) != 1:
        return False
    job = matches[0]
    if not (
        job["run_id"] == run_id and job["run_attempt"] == attempt and job["head_sha"] == sha
        and job["status"] == "completed" and job["conclusion"] in ("failure", "cancelled")
        and job["labels"] == ["macos-26"] and job["steps"] == []
        and job["runner_id"] in (0, None) and job["runner_name"] in ("", None)
    ):
        return False

    # Build the request from a numeric id in a validated repo-local URL; never
    # send the token to a host or a repository named in a job annotation.
    prefix = f"https://api.github.com/repos/{repo}/check-runs/"
    check = re.fullmatch(re.escape(prefix) + r"([1-9][0-9]*)", job["check_run_url"], re.I)
    if not check:
        return False
    notes = get(f"repos/{repo}/check-runs/{check[1]}/annotations?per_page=100")
    if not (
        isinstance(notes, list) and len(notes) == len(EXPECTED)
        and all(n["path"] == ".github" and not n["title"] for n in notes)
        and {(n["annotation_level"], n["message"]) for n in notes} == EXPECTED
    ):
        return False

    # Check the run last: the job could belong to a superseded attempt, or a
    # user may have cancelled the whole run. The workflow also uses !cancelled().
    run = get(run_path)
    return (
        run["id"] == run_id and run["run_attempt"] == attempt and run["head_sha"] == sha
        and run["status"] == "in_progress" and run["conclusion"] is None
    )


def main():
    try:
        retry = confirmed_capacity(
            os.environ["GITHUB_REPOSITORY"], int(os.environ["GITHUB_RUN_ID"]),
            int(os.environ["GITHUB_RUN_ATTEMPT"]), os.environ["GITHUB_SHA"],
            os.environ["APPLE_JOB_NAME"],
        )
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError) as error:
        # No retry on a protocol/permissions failure. Avoid logging response data.
        print(f"Cannot confirm runner capacity ({type(error).__name__}).", file=sys.stderr)
        retry = False
    value = str(retry).lower()
    print(f"Confirmed pre-start ARM capacity failure: {value}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        print(f"retry={value}", file=out)


if __name__ == "__main__":
    main()
