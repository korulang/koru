#!/bin/bash
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
check() {
    local x=$1 lo=$2 hi=$3 step=$4 skip=$5 i
    for ((i=lo; i<hi; i++)); do x=$(( (x + step) % i )); done
    test "$(./output)" = "$x"
    if grep -q '__koru_skip_n' output_emitted.zig; then
        test "$skip" = yes
    else
        test "$skip" = no
    fi
}
check 4 9 129 5 yes
cd "$work"
variant() {
    sed -e "s/4\[i64\]/$1[i64]/" -e "s/9\.\.129/$2..$3/" -e "s/value + 5/value + $4/" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    check "$@"
}
variant -97 3 93 7 yes
variant 9223372036854775800 2 86 7 yes
variant 0 100 103 2 yes
variant 0 2 43 1 no
variant 0 9 9 3 no

# Reading a different field cannot be treated as a recurrence.
sed -e 's/value: 4\[i64\]/value: 4[i64], other: 3[i64]/' -e 's/state.value +/state.other +/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
test "$(./output)" = 8
if grep -q '__koru_skip_n' output_emitted.zig; then exit 1; fi
