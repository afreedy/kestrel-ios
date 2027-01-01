#!/bin/bash
# iPhone and iPad tasks in Apple's own apps, in a simulator that exists only for this.
# It counts toward the plan of the Claude Code on this Mac, so it never runs by itself.
#   bash Tests/Benchmark/phones.sh build <iphone|ipad>
#   bash Tests/Benchmark/phones.sh <setup> <iphone|ipad> [seconds] [id,id]   starts clean, goes on where it stopped
#   bash Tests/Benchmark/phones.sh clean
set -euo pipefail
cd "$(dirname "$0")/../.."
export CLAUDE_BIN="${CLAUDE_BIN:-$(command -v claude)}"
b="$PWD/build/Benchmark"; mkdir -p "$b"
find_sim() { xcrun simctl list devices | grep "Kestrel benchmark $1 (" | grep -oE '[0-9A-F-]{36}' | head -1 || true; }
if [[ $1 == clean ]]; then for p in iphone ipad; do s=$(find_sim $p); [[ -z $s ]] || { xcrun simctl shutdown "$s" 2>/dev/null || true; xcrun simctl delete "$s"; }; done; exit; fi
what=$2 d="$PWD/build/Live-$2"; sim=$(find_sim "$what")
if [[ -z $sim ]]; then
  kind=$([[ $what == ipad ]] && echo iPad-Pro-11-inch-M5-12GB || echo iPhone-18-Pro)
  kind=$(xcrun simctl list devicetypes | grep -oE "com.apple.CoreSimulator.SimDeviceType.${kind%-12GB}[A-Za-z0-9-]*" | head -1)
  sim=$(xcrun simctl create "Kestrel benchmark $what" "$kind" "$(xcrun simctl list runtimes | grep -oE 'com.apple.CoreSimulator.SimRuntime.iOS-27-[0-9]+' | tail -1)")
fi
if [[ $1 == build ]]; then
  port=$((20000 + RANDOM % 20000)) key=$(node -e 'console.log(crypto.randomBytes(32).toString("base64url"))')
  mkdir -p "$d"; (umask 077; echo "port=$port key=$key" > "$d/pair")
  DIR=$d DEVICE=$what SIM=$sim PORT=$port KEY=$key EXTRA=Tests/Benchmark/Phone.swift BUILD_ONLY=1 bash Tests/Live/run.sh claude:sonnet
  xcrun simctl shutdown "$sim" || true; exit
fi
setup=$1 seconds=${3:-500}; . "$d/pair"; out="$b/${OUT:-sim}-$setup"; touch "$out-$what.jsonl" "$out-$what-turns.jsonl"
left=$(node -e 'const fs=require("fs"),[f,t,p,o]=process.argv.slice(1),done=new Set(fs.readFileSync(f,"utf8").split("\n").filter(Boolean).map(l=>JSON.parse(l).task));console.log(JSON.parse(fs.readFileSync(t)).filter(x=>x.platform===p&&!done.has(x.id)&&(!o||o.split(",").includes(x.id))).map(x=>x.id).join())' "$out-$what.jsonl" "${TASKS:-$PWD/Tests/Benchmark/tasks.json}" "$what" "${4:-}")
[[ -n $left ]] || { echo "$setup $what is complete"; exit; }
# Each setup starts with a simulator nobody used.
if [[ ! -s "$out-$what.jsonl" ]]; then xcrun simctl shutdown "$sim" 2>/dev/null || true; xcrun simctl erase "$sim"; fi
cat > "$d/arms.mjs" <<S
import { appendFileSync } from 'node:fs'; import { serve } from '$PWD/Bridge/mac.mjs'; import { Arms } from '$PWD/Tests/Benchmark/arms.mjs';
const claude = new Arms(l => appendFileSync('$out-$what-turns.jsonl', JSON.stringify(l) + '\n'), () => ({ setup: '$setup' }));
serve(Buffer.from('$key', 'base64url'), { claude }, { log: l => console.log(l), outside: false }).listen($port, '127.0.0.1');
process.on('SIGTERM', () => { claude.flush(); claude.close(); process.exit(0); });
S
node "$d/arms.mjs" > "$out-$what-arms.log" 2>&1 & bridge=$!
trap 'kill $bridge 2>/dev/null || true' EXIT
xcrun simctl bootstatus "$sim" -b > /dev/null
cd "$d"
TEST_RUNNER_BENCH_SETUP=$setup TEST_RUNNER_BENCH_TASKS="${TASKS:-$OLDPWD/Tests/Benchmark/tasks.json}" TEST_RUNNER_BENCH_RESULTS="$out-$what.jsonl" TEST_RUNNER_BENCH_ONLY=$left TEST_RUNNER_BENCH_SECONDS=$seconds \
  xcodebuild -scheme Live -project Live.xcodeproj -destination "platform=iOS Simulator,id=$sim" -derivedDataPath Derived -only-testing:LiveChecks/LiveChecks/testBenchmark -collect-test-diagnostics never test-without-building > "$out-$what.log" 2>&1 || true
grep -E "error:|Fatal" "$out-$what.log" | sort | uniq -c | head -5 || true
echo "$setup $what: $(wc -l < "$out-$what.jsonl") of 25"
