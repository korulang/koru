#!/bin/bash
# A compilation error or a different failing test cannot satisfy this case.
set -eu
cd "$(dirname "$0")"
status=0
output=$(zig test output_emitted.zig 2>&1) || status=$?
printf '%s\n' "$output"
if [ "$status" -eq 1 ] &&
    grep -Eq '^[0-9]+/[0-9]+ .*\.test\.This test passes\.\.\.OK$' <<<"$output" &&
    grep -Eq '^[0-9]+/[0-9]+ .*\.test\.This test should fail\.\.\.FAIL \(TestUnexpectedResult\)$' <<<"$output" &&
    grep -Eq '^[0-9]+ passed; 0 skipped; 1 failed\.$' <<<"$output"; then
    exit 0
fi
echo 'Expected only the named false assertion to fail' >&2
exit 1
