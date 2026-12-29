#!/bin/bash
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
check() {
    local x=$1 lo=$2 hi=$3 step=$4 skip=$5 i
    for ((i=lo; i<hi; i++)); do x=$(( (x + step) % i )); done
    test "$(./output)" = "$x"
    if ((step <= 1 && hi > lo)); then
        grep -q 'const __koru_unit_first:' output_emitted.zig
    elif grep -q '__koru_unit_first' output_emitted.zig; then
        exit 1
    fi
    if ((step == 2 && hi > lo)); then
        grep -q 'const __koru_double_first:' output_emitted.zig
    elif grep -q '__koru_double_first' output_emitted.zig; then
        exit 1
    fi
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
variant 0 100 103 2 no
variant 0 2 43 1 no
variant 0 9 9 3 no
variant 0 9 9 1 no
variant -97 101 129 1 no
variant -97 101 305 1 no
variant 9999 101 305 0 no
variant 9223372036854775806 1 2 1 no
variant 16 4294967200 4294967295 1 no
# A step of two can overtake the divisor immediately after the first step.
variant 6 9 12 2 no

# Signed spans, an exact crossing and one step on each side of it.
variant -60 101 126 7 yes
variant -60 101 127 7 yes
variant -60 101 128 7 yes
variant -60 101 129 7 yes
variant 8 9 10 2 no
variant -101 101 163 7 yes
variant 99 101 205 101 yes
variant 1 3 108 107 yes
variant 0 4294967100 4294967295 4294967100 yes
grep -q '__koru_skip_sum' output_emitted.zig

# At d=9, -7 + 2 gives -5. Reset divisors are 23, 46, 92, ...
for end in 23 24 25 46 47 48 92 93 94; do
    variant -7 9 "$end" 2 no
done
variant -17 4294967100 4294967295 2 no
variant 9223372036854775805 1 64 2 no
variant 1 5 61 3 yes

# Reading a different field cannot be treated as a recurrence.
sed -e 's/value: 4\[i64\]/value: 4[i64], other: 3[i64]/' -e 's/state.value +/state.other +/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
test "$(./output)" = 8
if grep -q '__koru_skip_n' output_emitted.zig; then exit 1; fi

# A literal on the left has the same value. Keep short loops unchanged.
sed -e 's/state.value + 5/5 + state.value/' -e 's/9\.\.129/9..73/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
check 4 9 73 5 yes

# Below the cutoff, subtraction, another cell and a changing increment.
sed -e 's/state.value + 5/5 + state.value/' -e 's/9\.\.129/9..72/' "$root/input.k" >input.k
for expr in '5 - state.value' '5 + state.other' '@as(i64, @intCast(j)) + state.value'; do
    sed -e '/^import /d' -e 's/value: 4\[i64\]/value: 4[i64], other: 3[i64]/' \
        -e "s/state.value + 5/$expr/" "$root/input.k" >>input.k
done
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -Eq '__koru_(skip_n|unit_first|double_first)' output_emitted.zig; then exit 1; fi
./output >actual
KORU_COLLAPSE_OFF=1 "$root/backend" output
./output >expected
diff -u expected actual
