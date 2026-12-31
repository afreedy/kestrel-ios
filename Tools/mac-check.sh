#!/bin/bash
# For the maintainer: run the Mac jobs of CI on this Mac instead of waiting for one of GitHub's.
#   bash Tools/mac-check.sh <pull request number>
# It tests what main would hold after the merge, in a clean checkout, one build at a time, and
# then prints the merge command. It never merges. It refuses pull requests from forks, because
# it runs their code on this computer: let GitHub test those.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${1:-}" =~ ^[0-9]+$ && $# == 1 ]] || { sed -n '3p' "$0" >&2; exit 2; }
pr=$1 repo=afreedy/kestrel-ios
field() { gh pr view "$pr" -R "$repo" --json "$1" -q ".$1"; }

[[ "$(field state)" == OPEN && "$(field baseRefName)" == main ]] || { echo "#$pr isn't open against main" >&2; exit 1; }
[[ "$(field isCrossRepository)" == false ]] || { echo "#$pr comes from a fork. Let GitHub test it." >&2; exit 1; }
[[ -d "$HOME/.cargo/bin" ]] && PATH="$HOME/.cargo/bin:$PATH"
for tool in xcodegen cargo; do
    command -v "$tool" >/dev/null || { echo "Install $tool first. See Docs/Development.md." >&2; exit 1; }
done

cache="$HOME/Library/Caches/kestrel-mac-check"; mkdir -p "$cache/node" "$cache/go"
exec 9>"$cache/lock"
lockf -s -t 0 9 || { echo "Another Mac check is running" >&2; exit 1; }

url="https://github.com/$repo.git"
git fetch -q "$url" main; main=$(git rev-parse FETCH_HEAD)
git fetch -q "$url" "pull/$pr/head"; head=$(git rev-parse FETCH_HEAD)
tree=$(git merge-tree --write-tree "$main" "$head") || { echo "#$pr conflicts with main" >&2; exit 1; }
commit=$(git commit-tree "$tree" -p "$main" -p "$head" -m "Check of #$pr")

mkdir -p build
work=$(mktemp -d "$PWD/build/mac-check.XXXXXXXX") logs="$PWD/build/mac-check-$pr"
finish() {
    mkdir -p "$logs"
    find "$work/build" -maxdepth 4 -name '*.log' -exec cp {} "$logs/" \; 2>/dev/null || true
    git worktree remove --force "$work" || true
}
trap finish EXIT
git worktree add -q --detach "$work" "$commit"
echo "Checking #$pr at ${head:0:9} merged into main at ${main:0:9}"

# Only downloads are reused, and the scripts check each one against its hash.
mkdir -p "$work/build/node" "$work/build/go"
[[ ! -f "$cache/sdk.zip" ]] || cp "$cache/sdk.zip" "$work/build/"
for kind in node go; do cp "$cache/$kind/"*.tar.gz "$work/build/$kind/" 2>/dev/null || true; done

node=$(bash "$work/Tools/node.sh" mac)
export RUSTUP_TOOLCHAIN=1.95.0
PATH="$node/bin:$PATH" caffeinate -i bash "$work/Tools/apple-checks.sh" host ipa app ui native mac-tests mac-app 9>&-
cp "$work/build/sdk.zip" "$cache/"
for kind in node go; do cp "$work/build/$kind/"*.tar.gz "$cache/$kind/"; done

echo "The Mac checks passed in $((SECONDS / 60)) minutes."
[[ "$(gh api "repos/$repo/commits/main" -q .sha)" == "$main" ]] || { echo "main has moved since. Run this again." >&2; exit 1; }
[[ "$(field headRefOid)" == "$head" ]] || { echo "#$pr has new commits. Run this again." >&2; exit 1; }
waiting=$(gh api "repos/$repo/commits/$head/check-runs?per_page=100" -q '
    ["Hygiene", "Bridge (ubuntu-latest)", "Bridge (windows-latest)", "Windows tests", "Windows package", "Away"]
    - [.check_runs[] | select(.app.id == 15368 and .conclusion == "success") | .name] | join(", ")')
[[ -z "$waiting" ]] || { echo "GitHub hasn't passed these yet, and they don't need a Mac: $waiting" >&2; exit 1; }
echo "Everything else passed on GitHub. To merge without waiting for its Macs:"
echo "  gh pr merge $pr -R $repo --squash --admin --match-head-commit $head"
