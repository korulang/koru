#!/bin/bash
set -eu
test "$(./output)" = 190
grep -q '__koru_lookup: .*8,9,2,2,' output_emitted.zig
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# Check the signed remainder fallback, partial blocks, the exact i64
# boundary and cases where a table must be refused.
variant() {
    local changes=$1 seed=$2 start=$3 weight=$4 modulus=$5 lookup=$6
    sed -e "s/3\[i64\]/$seed[i64]/" -e "s/-7\[i64\]/$start[i64]/" \
        -e "s/x \* 5/x * $weight/" -e "s/101/$modulus/g" -e "$changes" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    if grep -q '__koru_lookup:' output_emitted.zig; then
        test "$lookup" = yes
    else
        test "$lookup" = no
    fi
    local i k total=$start
    for ((i=0; i<37; i++)); do
        k=$(( (seed+i)*7 % modulus * 7 % modulus % 4 ))
        total=$((total + (k==0 ? 3+weight : k==1 ? 4+weight : 2)))
    done
    test "$(./output)" = "$total"
}
variant '' -17 -7 5 101 yes
variant '' 3 9223372036854775610 5 101 yes
variant '' 3 0 253 101 no
# Modulo two, only 0 and 1 occur. Indexing the unused default would trap.
variant 's/"xx"/""/' 3 0 5 2 no
