#!/bin/bash
set -eu
cd "$(dirname "$0")"

# Check both sides of substitution. The ordinary flow uses the real proc.
actual=$(zig run output_emitted.zig 2>&1) || { echo "$actual" >&2; exit 1; }
if [[ "$actual" != $'real release 5\nreal gate false\nreal gate true\nreal release 5' ]]; then
    echo "Unexpected ordinary cleanup trace, got '$actual'" >&2
    exit 1
fi

# Each test starts with a fresh counter. An empty generated test still
# prints OK, so also require the positive release assertions to reject a double count.
names=("explicit release once" "inferred release once" "explicit composed" "inferred composed" "granted exit releases" "mock consumes sole payload use" "mock consumes sole return use")
tests=$(zig test output_emitted.zig 2>&1) || { echo "$tests" >&2; exit 1; }
echo "$tests"
for name in "${names[@]}" "denied exit owes nothing"; do
    grep -Fq ".test.$name...OK" <<<"$tests"
done
if grep -Eq 'real (release|gate)' <<<"$tests"; then exit 1; fi

tmp=$(mktemp -d)
trap 'rm -f "$tmp/double.zig" "$tmp/swap.zig"; rmdir "$tmp"' EXIT
sed 's/releases += 1;/releases += 2;/' output_emitted.zig > "$tmp/double.zig"
expect_failures() {
    local file=$1 status=0 name
    shift
    result=$(zig test "$file" 2>&1) || status=$?
    if [[ $status != 1 ]]; then echo "$result" >&2; exit 1; fi
    for name in "$@"; do
        grep -Fq ".test.$name...FAIL (TestUnexpectedResult)" <<<"$result" || {
            echo "$result" >&2
            exit 1
        }
    done
}

expect_failures "$tmp/double.zig" "${names[@]}"
grep -Fq '.test.denied exit owes nothing...OK' <<<"$result"

# Preserve the payload and swap the two exit tags. Both assertions
# must detect the resulting difference in automatic cleanup.
sed -e 's/\.granted = 5/.swap = 5/g' -e 's/\.denied = 5/.granted = 5/g' \
    -e 's/\.swap = 5/.denied = 5/g' output_emitted.zig > "$tmp/swap.zig"
expect_failures "$tmp/swap.zig" "granted exit releases" "denied exit owes nothing"

# The same chain must satisfy the same obligations after substitution.
python3 check_obligations.py
