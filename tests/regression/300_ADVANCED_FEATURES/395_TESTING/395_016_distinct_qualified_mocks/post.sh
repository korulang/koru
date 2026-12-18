#!/bin/bash
set -eu
cd "$(dirname "$0")"

tests=$(zig test output_emitted.zig 2>&1) || { echo "$tests" >&2; exit 1; }
echo "$tests"
grep -Fq '.test.Separate keys...OK' <<<"$tests"

# Make both calls receive the same value. Each distinct binding must matter.
tmp=$(mktemp -d)
trap 'unlink "$tmp/alias.zig"; rmdir "$tmp"' EXIT
for change in 's/"BBB"/"A"/g' 's/"A"/"BBB"/g'; do
    sed "$change" output_emitted.zig >"$tmp/alias.zig"
    status=0
    result=$(zig test "$tmp/alias.zig" 2>&1) || status=$?
    if [[ $status != 1 ]] || ! grep -Fq '.test.Separate keys...FAIL (TestUnexpectedResult)' <<<"$result"; then
        echo "$result" >&2
        exit 1
    fi
done
