#!/bin/bash
set -eu
grep -q '__koru_hist_seen' output_emitted.zig
grep -Fq '[_]i64{5,2,9,}' output_emitted.zig

# Reuse this test's backend with fresh frontend ASTs. Run every variant,
# including the rejected ones, so a compiler error cannot satisfy a refusal.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
check_case() {
    local name=$1 rewrite=$2 expected=$3 admission=$4
    echo "$name"
    sed "$rewrite" "$root/${KORU_INPUT:-input.k}" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    test "$(./output)" = "$expected"
    if grep -q '__koru_hist_seen' output_emitted.zig; then
        test "$admission" = yes
    else
        test "$admission" = no
    fi
}
check_case 'short stream' 's/0\.\.31/0..2/' 14 yes
check_case 'direct induction variable' 's/mix(base: 2, pos: @as(i64, @intCast(j))): h |> slot(x: h)/slot(x: @as(i64, @intCast(j)))/' 165 yes
check_case 'individual count' 's/9 \* g + 2 \* r + 5 \* b/g:d }} {{ r:d }} {{ b/' '8 10 13' no
check_case 'aliased keys' 's/"red"/"blue"/g' 233 no
check_case 'different update' 's/n + 1/n + 2/g' 298 no

# Affine weights in bucket order, but reported in reverse. The first six
# iterations fill the map, leaving 62 full groups of 16 and five scalars.
affine='s/0\.\.31/0..1003/;s/9 \* g + 2 \* r + 5 \* b/1 * g + 3 * r + 5 * b/'
check_case 'descending weights' "$affine" 3117 yes
grep -q '__koru_hist_lanes' output_emitted.zig
check_case 'no saturation' "$affine;s/7, 19/7, 7/" 5015 yes
check_case 'wide modulus' "$affine;s/7, 19/7, 2147483649/" 3007 yes
if grep -q '__koru_hist_lanes' output_emitted.zig; then exit 1; fi
