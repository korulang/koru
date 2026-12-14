#!/bin/bash
set -eu
cd "$(dirname "$0")"

# Check both sides of substitution. The ordinary flow uses the real proc.
actual=$(zig run output_emitted.zig 2>&1) || { echo "$actual" >&2; exit 1; }
if [[ "$actual" != 'real release 5' ]]; then
    echo "Expected one real release from the ordinary flow, got '$actual'" >&2
    exit 1
fi

# Each test starts with a fresh counter. An empty generated test still
# prints OK, so also require all four assertions to reject a double count.
names=("explicit release once" "inferred release once" "explicit composed" "inferred composed")
tests=$(zig test output_emitted.zig 2>&1) || { echo "$tests" >&2; exit 1; }
echo "$tests"
for name in "${names[@]}"; do
    grep -Fq ".test.$name...OK" <<<"$tests"
done
if grep -Fq 'real release' <<<"$tests"; then exit 1; fi

tmp=$(mktemp -d)
trap 'unlink "$tmp/double.zig"; rmdir "$tmp"' EXIT
sed 's/releases += 1;/releases += 2;/' output_emitted.zig > "$tmp/double.zig"
status=0
result=$(zig test "$tmp/double.zig" 2>&1) || status=$?
if [[ $status != 1 ]]; then echo "$result" >&2; exit 1; fi
for name in "${names[@]}"; do
    grep -Fq ".test.$name...FAIL (TestUnexpectedResult)" <<<"$result" || {
        echo "$result" >&2
        exit 1
    }
done

# The same chain must satisfy the same obligations after substitution.
python3 check_obligations.py
