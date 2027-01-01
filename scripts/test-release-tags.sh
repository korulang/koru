#!/usr/bin/env bash
set -euo pipefail
hook="$(cd "$(dirname "$0")" && pwd)/release-pre-push"
test -x "$hook"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
git init -q
git config user.name Test
git config user.email test@example.invalid
mkdir src
echo 'const version = "0.2.0";' >src/main.zig
git add src/main.zig
git -c commit.gpgsign=false commit -qm initial
git tag -a v0.2.0 -m release
tag=$(git rev-parse v0.2.0)
head=$(git rev-parse HEAD)
zero=${head//?/0}
echo 'const version = "0.3.0";' >src/main.zig
check() {
    local expected=$1 ref=$2 new=$3 old=$4 result=allow
    "$hook" origin ignored <<<"HEAD $new $ref $old" || result=deny
    [[ $result == "$expected" ]] || { echo "unexpected $result for $ref" >&2; exit 1; }
}
check allow refs/heads/main "$head" "$zero"
check allow refs/tags/bench-v1 "$head" "$zero"
check allow refs/tags/v0.2.0 "$tag" "$zero"
check deny refs/tags/v0.2.0 "$head" "$zero"
check deny refs/tags/v0.2.0 "$zero" "$tag"
check deny refs/tags/v0.2.0 "$tag" "$head"
check deny refs/tags/v0.3.0 "$tag" "$zero"
git tag -a v0.3.0 -m mismatch
check deny refs/tags/v0.3.0 "$(git rev-parse v0.3.0)" "$zero"
echo 'release tag checks passed'
