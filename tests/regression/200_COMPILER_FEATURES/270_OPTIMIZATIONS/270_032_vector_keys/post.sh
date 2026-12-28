#!/bin/bash
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# An order-sensitive checksum catches transposed lanes and missing tails.
check() {
    local seed=$1 count=$2 vector=$3 total=0 i key score
    for ((i=0; i<count; i++)); do
        key=$(( (seed + i) * 7 % 101 * 7 % 101 % 4 ))
        score=$(( key < 0 ? 4 : key + 1 ))
        total=$(( (total * 11 + score) % 1000003 ))
    done
    test "$(./output)" = "$total"
    if grep -q '__koru_mod_lanes' output_emitted.zig; then
        test "$vector" = yes
    else
        test "$vector" = no
    fi
}
check 3 37 yes
cd "$work"
variant() {
    sed -e "s/3\[i64\]/$1[i64]/" -e "s/0\.\.37/0..$2/" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    check "$1" "$2" "$3"
}
variant -23 37 yes
variant 188232082384791308 37 yes
variant 3 16 yes
variant 3 15 no

# A changing capture field must never be hoisted as the seed.
sed -e 's/r\.seed +/a.total +/' -e 's/total: 0\[i64\]/total: r.seed - 3/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_mod_lanes' output_emitted.zig; then exit 1; fi
total=0
for ((i=0; i<37; i++)); do
    total=$(( (total * 11 + (total + i) * 7 % 101 * 7 % 101 % 4 + 1) % 1000003 ))
done
test "$(./output)" = "$total"
