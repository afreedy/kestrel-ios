#!/usr/bin/env python3
"""Offline repository hygiene and consistency check for kestrel-ios.

Checks all git-tracked files for:
- Broken symlinks (including Mac/Sources/KestrelMac/Shared links)
- Personal home directory paths (/Users/<name>, /home/<name>, C:\\Users\\<name>)
- Embedded private key blocks, API tokens, or hardware UDIDs
- Required license, notice, and security files
- Sync between iOS/App/FlightFault.swift codes and Docs/Troubleshooting.md
- Shell scripts that don't parse
- Workflows with unpinned actions, pull_request_target, or a job the required check leaves out
"""

from pathlib import Path
import re
import subprocess
import sys

REPO_ROOT = Path(__file__).resolve().parent.parent
SELF_REL = "Tools/hygiene-check.py"

REQUIRED_FILES = ("LICENSE", "NOTICE", "SECURITY.md", "CONTRIBUTING.md", "VERSION")

PATTERNS = [
    (
        "personal_home_path",
        re.compile(r"/Users/[A-Za-z0-9._-]+|/home/[A-Za-z0-9._-]+|C:\\Users\\[A-Za-z0-9._-]+"),
    ),
    (
        "private_key_block",
        re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |PGP )?PRIVATE KEY-----"),
    ),
    (
        "api_token",
        re.compile(r"\b(?:sk-(?:proj-|ant-)[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})\b"),
    ),
    (
        "apple_udid",
        re.compile(r"\b[0-9A-F]{8}-[0-9A-F]{16}\b"),
    ),
]


def tracked_paths() -> list[str]:
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=REPO_ROOT,
        check=True,
        capture_output=True,
        text=True,
    )
    return [name for name in result.stdout.split("\0") if name]


def check_fault_catalogue(findings: list[str]) -> None:
    fault_file = REPO_ROOT / "iOS/App/FlightFault.swift"
    guide_file = REPO_ROOT / "Docs/Troubleshooting.md"
    if not fault_file.is_file() or not guide_file.is_file():
        findings.append("missing iOS/App/FlightFault.swift or Docs/Troubleshooting.md")
        return

    fault_text = fault_file.read_text(encoding="utf-8")
    guide_text = guide_file.read_text(encoding="utf-8")

    fault_codes = [int(m) for m in re.findall(r"Self\(code:\s*(\d+)\s*,", fault_text)]
    guide_codes = [int(m) for m in re.findall(r"(?m)^### MD-(\d+)\s*$", guide_text)]

    if not fault_codes or not guide_codes:
        findings.append("no fault codes found, so this check no longer matches how they are written")
    if len(fault_codes) != len(set(fault_codes)):
        findings.append("iOS/App/FlightFault.swift contains duplicate fault codes")
    if len(guide_codes) != len(set(guide_codes)):
        findings.append("Docs/Troubleshooting.md contains duplicate MD-xx headings")

    missing_in_guide = sorted(set(fault_codes) - set(guide_codes))
    extra_in_guide = sorted(set(guide_codes) - set(fault_codes))
    if missing_in_guide:
        findings.append(
            "Docs/Troubleshooting.md is missing sections for: "
            + ", ".join(f"MD-{code}" for code in missing_in_guide)
        )
    if extra_in_guide:
        findings.append(
            "Docs/Troubleshooting.md has stale sections not in FlightFault.swift: "
            + ", ".join(f"MD-{code}" for code in extra_in_guide)
        )


def check_scripts(paths: list[str], findings: list[str]) -> None:
    for rel in paths:
        if rel.endswith(".sh") and (REPO_ROOT / rel).is_file():
            result = subprocess.run(["bash", "-n", rel], cwd=REPO_ROOT, capture_output=True, text=True)
            if result.returncode:
                findings.append(f"{rel}: doesn't parse: {result.stderr.strip()[:200]}")


def check_workflows(paths: list[str], findings: list[str]) -> None:
    for rel in paths:
        if not re.fullmatch(r"\.github/workflows/[^/]+\.ya?ml", rel) or not (REPO_ROOT / rel).is_file():
            continue
        text = (REPO_ROOT / rel).read_text(encoding="utf-8")
        for used in re.findall(r"(?m)^\s*(?:-\s+)?uses:\s*(\S+)", text):
            if not used.startswith("./") and not re.search(r"@[0-9a-f]{40}$", used):
                findings.append(f"{rel}: pin {used} to a full commit SHA")
        # It gives code from a fork this repository's secrets and write access.
        if re.search(r"(?m)^[^#\n]*\bpull_request_target\b", text):
            findings.append(f"{rel}: pull_request_target isn't allowed")

    gate_file = REPO_ROOT / ".github/workflows/ci.yml"
    if not gate_file.is_file():
        findings.append("missing .github/workflows/ci.yml")
        return
    jobs = gate_file.read_text(encoding="utf-8").partition("\njobs:\n")[2]
    names = set(re.findall(r"(?m)^  ([A-Za-z0-9_-]+):\s*$", jobs))
    needs = re.search(r"(?m)^  all-checks:\n(?:    .*\n)*?    needs: \[([^\]]*)\]", jobs)
    listed = {name.strip() for name in needs.group(1).split(",")} if needs else set()
    if names - {"all-checks"} != listed:
        odd = ", ".join(sorted((names - {"all-checks"}) ^ listed))
        findings.append(f".github/workflows/ci.yml: all-checks must need every other job. Check: {odd}")


def main() -> int:
    findings: list[str] = []
    paths = tracked_paths()

    for rel in REQUIRED_FILES:
        if not (REPO_ROOT / rel).is_file():
            findings.append(f"missing required file: {rel}")

    for rel in paths:
        path = REPO_ROOT / rel
        if path.is_symlink():
            if not path.exists():
                findings.append(f"{rel}: broken symlink -> {path.readlink()}")
            continue
        if rel == SELF_REL or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            for name, pattern in PATTERNS:
                if pattern.search(line):
                    # Logs are public, so never print what was found.
                    findings.append(f"{rel}:{lineno}: [{name}]")

    check_fault_catalogue(findings)
    check_scripts(paths, findings)
    check_workflows(paths, findings)

    if findings:
        print(f"Hygiene check failed with {len(findings)} finding(s):", file=sys.stderr)
        for item in findings:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print(f"Hygiene check passed ({len(paths)} tracked paths checked, 0 findings).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
