#!/usr/bin/env python3
"""Decide whether a CI run needs GitHub's scarce Macs, and write mac=true or mac=false.

A pull request needs them unless every file it changes is listed below. A push to main needs
them unless the pull request behind it passed All checks with exactly these files, so a merge
that skipped the checks is still tested. Anything unclear needs them.
"""

import json
import os
import re
import subprocess
import sys

# Nothing the Mac jobs build or test reads these. Tests/Flight/Faults.swift reads
# Troubleshooting.md, and both apps carry Docs/Licenses.
NOT_FOR_MAC = re.compile(
    r"Windows/.+|Design/.+|Docs/(?!Licenses/|Troubleshooting\.md$).+|[^/]+\.md"
    r"|\.github/(?:ISSUE_TEMPLATE/.+|PULL_REQUEST_TEMPLATE\.md|CODEOWNERS)"
)
GITHUB_ACTIONS_APP = 15368


def run(*command: str) -> str:
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def api(path: str):
    return json.loads(run("gh", "api", path))


def files_need_mac(files: list[str]) -> bool:
    return not files or any(not NOT_FOR_MAC.fullmatch(name) for name in files)


def already_passed(repo: str, sha: str) -> bool:
    tree = api(f"repos/{repo}/git/commits/{sha}")["tree"]["sha"]
    for pull in api(f"repos/{repo}/commits/{sha}/pulls"):
        head = pull["head"]["sha"]
        if pull["merge_commit_sha"] != sha or api(f"repos/{repo}/git/commits/{head}")["tree"]["sha"] != tree:
            continue
        checks = api(f"repos/{repo}/commits/{head}/check-runs?check_name=All%20checks&filter=latest")["check_runs"]
        results = [check["conclusion"] for check in checks if check["app"]["id"] == GITHUB_ACTIONS_APP]
        if results and all(result == "success" for result in results):
            return True
    return False


def decide(event: str, repo: str, sha: str) -> tuple[bool, str]:
    if event == "pull_request":
        # The checkout is the merge commit, so its first parent is main. A move counts as both paths.
        files = run("git", "diff", "--name-only", "--no-renames", "-z", f"{sha}^1", sha).split("\0")
        if files_need_mac([name for name in files if name]):
            return True, "the change can affect the iPhone or Mac app"
        return False, "only documentation, design or Windows files changed"
    if event == "push" and already_passed(repo, sha):
        return False, "the pull request already passed with exactly these files"
    return True, "these files haven't passed on GitHub's Macs yet"


def main() -> int:
    try:
        needed, why = decide(os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"])
    except (subprocess.CalledProcessError, KeyError, TypeError, ValueError) as error:
        needed, why = True, f"couldn't tell ({type(error).__name__})"
    print(f"Mac jobs {'run' if needed else 'skipped'}: {why}.")
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(f"mac={str(needed).lower()}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
