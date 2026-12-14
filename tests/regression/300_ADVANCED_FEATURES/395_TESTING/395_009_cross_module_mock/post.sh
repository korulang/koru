#!/bin/bash
set -eu
cd "$(dirname "$0")"

names=("Cross-module mock with failed branch" "Cross-module mock should return 3 lines")
tests=$(zig test output_emitted.zig 2>&1) || { echo "$tests" >&2; exit 1; }
echo "$tests"
for name in "${names[@]}"; do
    grep -Fq ".test.$name...OK" <<<"$tests"
done

# Each mock must supply its own terminal value. A real read of a missing
# file could also yield a nonempty error message.
tmp=$(mktemp -d)
trap 'unlink "$tmp/changed.zig"; rmdir "$tmp"' EXIT
sed -e 's/"mocked file read error"/""/g' -e 's/\.done = 3 /.done = 4 /g' \
    output_emitted.zig >"$tmp/changed.zig"
status=0
result=$(zig test "$tmp/changed.zig" 2>&1) || status=$?
if [[ $status != 1 ]]; then echo "$result" >&2; exit 1; fi
for name in "${names[@]}"; do
    grep -Fq ".test.$name...FAIL (TestUnexpectedResult)" <<<"$result" || {
        echo "$result" >&2
        exit 1
    }
done
