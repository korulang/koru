#!/bin/bash
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Check every position independently, including the five-element tail.
check() {
    local seed=$1 size=$2 modulus=$3 vector=$4 i
    ./output >"$work/actual"
    {
        for ((i=0; i<size; i++)); do
            echo $(( ((seed + i) * 7 % modulus) * 7 % modulus % 13 ))
        done
        echo "$seed"
    } >"$work/expected"
    diff -u "$work/expected" "$work/actual"
    if grep -q '__koru_grid_lane' output_emitted.zig; then
        test "$vector" = yes
    else
        test "$vector" = no
    fi
}
check 3 37 101 yes
cd "$work"
variant() {
    local seed=$1 size=$2 modulus=$3 vector=$4
    sed -e "s/3\[i64\]/$seed[i64]/" -e "s/37/$size/g" -e "s/101/$modulus/" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    check "$seed" "$size" "$modulus" "$vector"
}
# Signed inputs and the first seed beyond the product bound use scalar calls.
variant -23 37 101 yes
variant 188232082384791307 37 101 yes
variant 188232082384791308 37 101 yes
variant 3 16 101 yes
variant 3 15 101 no
variant 3 37 2147483649 no

# The same loop at file scope carries its template on the flow itself.
sed -e '/^capture /d' -e 's/^! as state |> //' -e 's/mix(state.seed,/mix(seed: 3,/' \
    -e 's/^  |> for/for/' -e '/^| captured result/c\
std/io:print.ln("3")' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
check 3 37 101 yes

# An induction-dependent seed would produce the wrong stream if hoisted.
sed 's/mix(state.seed,/mix(seed: @as(i64, @intCast(j)),/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
{
    for ((i=0; i<37; i++)); do echo $((2 * i * 49 % 101 % 13)); done
    echo 3
} >expected
diff -u expected actual
if grep -q '__koru_grid_lane' output_emitted.zig; then exit 1; fi
