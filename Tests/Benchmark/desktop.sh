#!/bin/bash
# Mac and Windows tasks on the pretend desktop, with the app's own planner and a real model.
# It counts toward the plan of the Claude Code on this Mac, so it never runs by itself.
#   bash Tests/Benchmark/desktop.sh <setup> <mac|windows|both> [tasks.json] [id,id]
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.dotnet:$PATH" CLAUDE_BIN="${CLAUDE_BIN:-$(command -v claude)}"
setup="$1" which="${2:-both}" d="$PWD/build/Benchmark"; mkdir -p "$d"
[[ -x "$d/world" ]] || swiftc -O -swift-version 5 -parse-as-library Tests/Benchmark/World.swift -o "$d/world" 2>/dev/null
export KESTREL_BENCH="$setup" KESTREL_BENCH_WORLD="$d/world" KESTREL_BENCH_TASKS="${3:-$PWD/Tests/Benchmark/tasks.json}" KESTREL_BENCH_PORT=$((20000 + RANDOM % 20000))
[[ -z "${4:-}" ]] || export KESTREL_BENCH_ONLY="$4"
out="$d/${OUT:-run}-$setup"; : > "$out-turns.jsonl"
node Tests/Benchmark/arms.mjs "$KESTREL_BENCH_PORT" "$out-turns.jsonl" > "$out-arms.log" 2>&1 & arms=$!
trap 'kill $arms 2>/dev/null || true' EXIT
until grep -q ready "$out-arms.log"; do sleep 0.1; kill -0 $arms; done
run() { # platform, command…
  local name=$1; shift; : > "$out-$name.jsonl"
  KESTREL_BENCH_RESULTS="$out-$name.jsonl" "$@" > "$out-$name.log" 2>&1 || { echo "$name failed"; tail -5 "$out-$name.log"; }
}
[[ $which == windows ]] || run mac swift test --skip-build --package-path Mac --filter Bench & a=$!
[[ $which == mac ]] || run windows dotnet test --no-build Windows/Tests --filter Bench & b=$!
wait $a $b; sleep 3
cat "$out-arms.log" | grep -v ready || true
wc -l "$out"-*.jsonl
