#!/usr/bin/env python3
"""Ask again when GitHub had no Mac for a CI run.

GitHub cancels a job that waits 15 minutes for a machine (actions/runner-images#15616).
This reruns those jobs, up to MAX_ATTEMPTS runs in all. It leaves the run alone if anything
really failed, someone cancelled it, or a newer commit replaced it.
  python3 Tools/retry-macs.py <run id>             rerun and watch until it settles
  python3 Tools/retry-macs.py <run id> --dry-run   say what it would do about each attempt
"""

import json
import os
import subprocess
import sys
import time

MAX_ATTEMPTS = 5
NO_MACHINE = "not acquired by Runner"
REPO = os.environ.get("GITHUB_REPOSITORY", "afreedy/kestrel-ios")


def api(path: str, *options: str):
    # It can watch for hours, so one failed read doesn't end it. A rerun is only asked for once.
    tries = 1 if options else 4
    for left in reversed(range(tries)):
        result = subprocess.run(["gh", "api", f"repos/{REPO}/{path}", *options], capture_output=True, text=True)
        if result.returncode == 0:
            return json.loads(result.stdout) if result.stdout.strip() else None
        if left:
            time.sleep(15)
    sys.exit(f"GitHub refused {path}: {result.stderr.strip()[:200]}")


def got_no_machine(job: dict) -> bool:
    if job["conclusion"] != "cancelled" or job["runner_id"] or job["steps"]:
        return False
    return any(NO_MACHINE in (note["message"] or "") for note in api(f"check-runs/{job['id']}/annotations"))


def only_lacked_machines(run_id: str, attempt: int) -> tuple[bool, str]:
    jobs = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    # All checks fails whenever another job does.
    bad = [job for job in jobs if job["conclusion"] not in ("success", "skipped") and job["name"] != "All checks"]
    if not bad:
        return False, "no other job failed"
    real = [job["name"] for job in bad if not got_no_machine(job)]
    if real:
        return False, "failed or cancelled for another reason: " + ", ".join(real)
    return True, "no machine for " + ", ".join(job["name"] for job in bad)


def still_wanted(run: dict) -> bool:
    if run["event"] == "pull_request":
        pulls = api("pulls?state=open&per_page=100")
        return any(pull["head"]["sha"] == run["head_sha"] for pull in pulls)
    return api(f"commits/{run['head_branch']}")["sha"] == run["head_sha"]


def main() -> int:
    run_id = sys.argv[1]
    run = api(f"actions/runs/{run_id}")
    if "--dry-run" in sys.argv[2:]:
        for attempt in range(1, run["run_attempt"] + 1):
            again, why = only_lacked_machines(run_id, attempt)
            print(f"attempt {attempt}: {'retry' if again else 'leave'}, {why}")
        return 0
    while True:
        if run["status"] != "completed":
            time.sleep(60)
            run = api(f"actions/runs/{run_id}")
            continue
        attempt = run["run_attempt"]
        if run["conclusion"] == "success":
            print(f"Attempt {attempt} passed.")
            return 0
        again, why = only_lacked_machines(run_id, attempt)
        print(f"Attempt {attempt}: {why}.", flush=True)
        if not again:
            return 0
        if attempt >= MAX_ATTEMPTS:
            print(f"Stopped after {attempt} attempts. Rerun the failed jobs by hand later.")
            return 0
        if not still_wanted(run):
            print("A newer commit replaced this one, or its pull request is closed.")
            return 0
        api(f"actions/runs/{run_id}/rerun-failed-jobs", "--method", "POST")
        while run["run_attempt"] == attempt:
            time.sleep(10)
            run = api(f"actions/runs/{run_id}")


if __name__ == "__main__":
    sys.exit(main())
