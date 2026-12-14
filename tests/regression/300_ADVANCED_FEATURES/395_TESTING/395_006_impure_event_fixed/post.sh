#!/bin/bash
# Zig also exits zero when no generated test ran.
set -eu
cd "$(dirname "$0")"
status=0
output=$(zig test output_emitted.zig 2>&1) || status=$?
printf '%s\n' "$output"
if [ "$status" -ne 0 ]; then exit "$status"; fi
grep -Eq '^[0-9]+/[0-9]+ .*\.test\.Impure event with override works\.\.\.OK$' <<<"$output" || {
    echo 'Missing passing mock substitution test' >&2
    exit 1
}

# A named but empty test would still print OK. Replacing the mock string
# with the real five-byte result must trip this test's length assertion.
scratch=$(mktemp -d)
trap 'rm -f "$scratch/output_emitted.zig"; rmdir "$scratch"' EXIT
sed 's/"TestUser"/"Alice"/g' output_emitted.zig >"$scratch/output_emitted.zig"
status=0
mutant=$(zig test "$scratch/output_emitted.zig" 2>&1) || status=$?
if [ "$status" -ne 1 ] ||
    ! grep -Eq '^[0-9]+/[0-9]+ .*\.test\.Impure event with override works\.\.\.FAIL \(TestUnexpectedResult\)$' <<<"$mutant" ||
    ! grep -Eq '^[0-9]+ passed; 0 skipped; 1 failed\.$' <<<"$mutant"; then
    printf 'Expected the changed mock to break the named assertion\n%s\n' "$mutant" >&2
    exit 1
fi
echo 'Changing the mock result triggered the expected assertion'
