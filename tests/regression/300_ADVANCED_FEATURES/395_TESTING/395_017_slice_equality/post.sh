#!/bin/bash
set -eu
cd "$(dirname "$0")"

tests=$(zig test output_emitted.zig 2>&1) || { echo "$tests" >&2; exit 1; }
echo "$tests"
grep -Fq '.test.equal bytes in distinct buffers...OK' <<<"$tests"
grep -Fq '.test.literal versus buffer...OK' <<<"$tests"

# Preserve both addresses and lengths. Only the second byte changes.
tmp=$(mktemp -d)
trap 'unlink "$tmp/different.zig"; rmdir "$tmp"' EXIT
sed '/var right =/s/65, 66/65, 67/' output_emitted.zig >"$tmp/different.zig"
result=$(zig test "$tmp/different.zig" --test-filter 'equal bytes' 2>&1) && exit 1
grep -Fq 'first difference occurs at index 1' <<<"$result" &&
    grep -Fq 'panic: assert.eq failed' <<<"$result" || { echo "$result" >&2; exit 1; }
