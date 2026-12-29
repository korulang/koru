#!/bin/bash
set -eu
test "$(./output)" = 442
grep -q 'const __koru_root_sum:' output_emitted.zig
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# Independently evaluate the roots at both sides of square boundaries.
# Include the top of the u32 domain and an accumulator that ends at maxInt.
python3 - "$root/input.k" <<'PY'
from math import isqrt
from pathlib import Path
import sys

decl, loop = Path(sys.argv[1]).read_text().split('capture { acc:', 1)
loop = 'capture { acc:' + loop
cases = [(0,1), (0,2), (1,3), (2,4), (4,5), (3,10), (11,17), (24,25),
         (25,26), (26,37), (99,102), (65535,65538), (4294967280,4294967295)]
source, expected = [decl], []
for lo, hi in cases:
    total = sum(isqrt(i) for i in range(lo, hi))
    seed = 2**63 - 1 - total if lo == 11 else -11
    source.append(loop.replace('7..83', f'{lo}..{hi}').replace('-11[i64]', f'{seed}[i64]'))
    expected.append(str(seed + total))
Path('input.k').write_text('\n'.join(source))
Path('expected').write_text('\n'.join(expected) + '\n')
Path('count').write_text(str(len(cases)))
PY
build() {
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
}
build
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_root_sum:' output_emitted.zig)" = "$(cat count)"

# A different initial estimate, stopping condition, recursive argument,
# returned value or accumulator update invalidates the proof.
refuse() {
    sed "$1" "$root/input.k" >input.k
    build
    if grep -q '__koru_root_sum' output_emitted.zig; then exit 1; fi
    test "$(./output)" = "$2"
}
refuse 's/refine(n, x: n)/refine(n, x: 1)/' 65
refuse 's/>= x)/>= x - 1)/' 480
refuse '/else |> refine(n, x: @/s/x: @divTrunc(x + @divTrunc(n, x), 2)/x: 1/' 65
refuse 's/then -> x/then -> x + 1/' 518
refuse 's/a.acc + s/a.acc - s/' -464

# The two-argument path in the same range-sum pass must prove Euclid's
# recurrence. Compare every result with Python and the unfused program.
cat >common.k <<'KORU'
import std/io
pub tor common { a: i64, b: i64 } -> i64
common = if(b == 0)
| then -> a
| else |> common(a: b, b: @rem(a, b)): v -> v
KORU
python3 - <<'PY'
from math import gcd
from pathlib import Path

program = [Path('common.k').read_text()]
expected = []
for n in (1, 2, 7, 9, 36, 120, 1234567, 2147483647):
    for lo, hi in [(0, 1), (0, 61), (17, 101), (4294967270, 4294967295)]:
        total = sum(gcd(i, n) for i in range(lo, hi))
        seed = 2**63 - 1 - total if lo == 17 else -93
        program.append(f'''
capture {{ acc: {seed}[i64] }}
! as s |> for({lo}..{hi})
    ! each i |> common(a: @as(i64, @intCast(i)), b: {n}): g |> captured {{ acc: s.acc + g }}
| captured r |> std/io:print.ln("{{{{ r.acc:d }}}}")''')
        expected.append(str(seed + total))
Path('input.k').write_text('\n'.join(program))
Path('expected').write_text('\n'.join(expected) + '\n')
PY
build
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_gcd_sum:' output_emitted.zig)" = 32
KORU_COLLAPSE_OFF=1 "$root/backend" output
./output >actual
diff -u expected actual

# Wrong base, recursive edge, forwarding, accumulator or operand.
# Also exercise both compile-time work limits.
cat >>common.k <<'KORU'
capture { acc: 0[i64] }
! as s |> for(1..55)
    ! each i |> common(a: @as(i64, @intCast(i)), b: 36): g |> captured { acc: s.acc + g }
| captured r |> std/io:print.ln("{{ r.acc:d }}")
KORU
for change in 's/then -> a/then -> b/' 's/b == 0/b < 2/' 's/@rem(a, b)/@rem(a + 1, b)/' \
              's/: v -> v/: v -> v + 1/' 's/s.acc + g/s.acc - g/' \
              's/b: 36/b: @as(i64, @intCast(i))/' 's/b: 36/b: 0/' \
              's/b: 36/b: 2147483648/' 's/b: 36/b: 73513440/'; do
    sed "$change" common.k >input.k
    build
    if grep -q '__koru_gcd_sum' output_emitted.zig; then exit 1; fi
    ./output >actual
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done

# Count columns whose GCD with a fixed row is one. Exercise the guarded
# row shortcut, including six distinct factors, and the original tail loop.
sed '/^capture /,$d' common.k >rows.k
cat >>rows.k <<'KORU'
pub tor count-row { row: i64, col: i64, total: i64 } -> i64
count-row = if(col == 0)
| then -> total
| else |> common(a: row, b: col): divisor |> if(divisor == 1)
    | then |> count-row(row, col: col - 1, total: total + 1): v -> v
    | else |> count-row(row, col: col - 1, total): v -> v
KORU
python3 - <<'PY'
from math import gcd
from pathlib import Path
program = [Path('rows.k').read_text()]
expected = []
for row in (0, 1, 2, 8, 30, 121, 2000, 30030, 65521, 65535, 65536):
    for col in (0, 63, 64, 217):
        count = sum(gcd(row, j) == 1 for j in range(1, col + 1))
        seed = 2**63 - 1 - count if col == 217 else -9
        program.append(f'count-row(row: {row}, col: {col}, total: {seed}): r |> std/io:print.ln("{{{{ r:d }}}}")')
        expected.append(str(seed + count))
Path('input.k').write_text('\n'.join(program))
Path('expected').write_text('\n'.join(expected) + '\n')
PY
build
./output >actual
diff -u expected actual
grep -q '__koru_coprime' output_emitted.zig
KORU_COLLAPSE_OFF=1 "$root/backend" output
./output >actual
diff -u expected actual

echo 'count-row(row: 30, col: 113, total: 2): r |> std/io:print.ln("{{ r:d }}")' >>rows.k
for change in 's/divisor == 1/divisor == 2/' 's/total + 1/total + 2/' \
              's/b: col)/b: row)/' 's/then -> total/then -> total + 1/' \
              's/@rem(a, b)/@rem(a + 1, b)/' 's/total): v/total: total + 1): v/' \
              's/count-row(row, col/count-row(row: row + 1, col/' 's/: v -> v$/: v -> v + 1/'; do
    sed "$change" rows.k >input.k
    build
    if grep -q '__koru_coprime' output_emitted.zig; then exit 1; fi
    ./output >actual
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done

# Integer addition commutes. Preserve the subtraction refusal above.
sed 's/a.acc + s/s + a.acc/' "$root/input.k" >input.k
build
test "$(./output)" = 442
grep -q 'const __koru_root_sum:' output_emitted.zig

# Either Euclidean input may be fixed. The nonnegative range also
# permits @mod. Compare the same cases with no reduction.
sed -e '/^capture /,$d' -e 's/b == 0/0 == b/' -e 's/@rem(/@mod(/' common.k >input.k
cat >>input.k <<'KORU'
capture { steps: -5[i64] }
! as state |> for(17..173)
    ! each i |> common(a: 96, b: @as(i64, @intCast(i))): t |> captured { steps: t + state.steps }
| captured r |> std/io:print.ln("{{ r.steps:d }}")
KORU
build
test "$(./output)" = 879
grep -q 'const __koru_gcd_sum:' output_emitted.zig
KORU_COLLAPSE_OFF=1 "$root/backend" output
test "$(./output)" = 879
