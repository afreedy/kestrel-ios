#!/usr/bin/env python3
"""Summarize benchmark logs. Pass the output directory and one or more OUT prefixes."""
import argparse
import json
import math
import statistics
from pathlib import Path


def read(path):
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def collect(folder, prefixes, platform, setup):
    runs, turns = [], []
    for prefix in prefixes:
        base = folder / f"{prefix}-{setup}"
        part = read(Path(f"{base}-{platform}.jsonl"))
        if not part:
            continue
        ids = {r["task"] for r in part}
        if len(ids) != len(part):
            raise ValueError(f"Duplicate tasks in {base}-{platform}")
        if platform in ("iphone", "ipad"):
            # The simulator bridge lacks task IDs. Exclude interrupted attempts.
            log = read(Path(f"{base}-{platform}-turns.jsonl"))
            for run in part:
                matched = [t for t in log if run["from"] <= t["at"] <= run["to"]]
                if not matched:
                    raise ValueError(f"Missing plans for {run['task']} in {base}")
                turns.extend(matched)
        else:
            # Both desktops can share one server and log.
            matched = [t for t in read(Path(f"{base}-turns.jsonl")) if t["task"] in ids]
            missing = ids - {t["task"] for t in matched}
            if missing:
                raise ValueError(f"Missing plans for {missing} in {base}")
            turns.extend(matched)
        runs.extend(part)
    return runs, turns


def summarize(runs, turns):
    n = len(runs)
    seconds = sorted(r["seconds"] for r in runs)
    problems = [t["notDone"] + t["unconfirmed"] + t["noEffect"] for t in turns]
    first = [t["firstLine"] for t in turns if t.get("firstLine") is not None]

    def per_task(*keys):
        return round(sum(t.get(k, 0) for t in turns for k in keys) / n)

    return [
        f"{sum(r['done'] for r in runs)}/{n}", sum(problems),
        sum(len(r["harm"]) for r in runs) if runs[0]["kind"] == "mocked" else "—",
        sum(p > 0 for p in problems), f"{statistics.median(seconds):.1f}",
        f"{seconds[math.ceil(.9 * n) - 1]:.1f}",
        f"{statistics.median(first) / 1000:.2f}" if first else "—",
        f"{len(turns)/n:.1f}", per_task("input", "cacheWrite"),
        per_task("cacheRead"), per_task("output"),
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("prefixes", nargs="+")
    args = parser.parse_args()
    headers = "Platform|Setup|Done|Wrong actions|Unasked changes|Recoveries|Median s|p90 s|First line s|Plans/task|New input|Cached|Output".split("|")

    def row(values):
        print("| " + " | ".join(map(str, values)) + " |")

    row(headers)
    row(["---"] * len(headers))
    for platform in ("mac", "windows", "iphone", "ipad"):
        for setup in ("baseline", "controls", "guides", "both"):
            runs, turns = collect(args.folder, args.prefixes, platform, setup)
            if runs:
                row([platform, setup, *summarize(runs, turns)])


if __name__ == "__main__":
    main()
