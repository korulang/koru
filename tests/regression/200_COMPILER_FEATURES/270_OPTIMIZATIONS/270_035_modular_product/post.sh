#!/bin/bash
set -eu
test "$(./output)" = 597
grep -q 'const __koru_product_factor: u64 = 481;' output_emitted.zig

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# Check every tail length with a non-unit seed. Also exercise signed and
# out-of-range seeds, zero factors, reversed operands, and both width guards.
python3 - <<'PY'
from pathlib import Path

cases = [(37, 11, 75+t, 1000000007, False, True) for t in range(16)]
# Keep all lane tails above the constant-fold budget too.
cases += [(37, 11, 11+4112+t, 1000000007, False, True) for t in range(16)]
cases += [
    (-1000000008, 101, 4197, 1000000007, False, True),
    (-1000000008, 101, 4198, 1000000007, True, True),
    (4294967289, 101, 4197, 4294967291, True, True),
    (7, 101, 70101, 65519*65521, False, True),
    (-13, 3, 78, 1009, False, True),
    # The range includes 31 and 37 separately, but excludes 41.
    (-5, 6, 38, 31*37, False, True),
    (7, 6, 38, 31*41, True, True),
    (7, 3, 41, 41, False, True),
    (7, 3, 42, 41, True, True),
    # 32! has exactly 31 factors of two. 34! has 32.
    (1, 1, 33, 2**31, False, True),
    (1, 1, 33, 2**32, False, True),
    (-1, 1, 35, 2**32, True, True),
    (-1010, 7, 40, 1009, True, True),
    (-2**63, 1, 95, 1009, False, True),
    (-2**63, 0, 71, 257, True, True),
    (2**63-1, 1, 83, 1009, False, True),
    (-4294967295, 2147483617, 2147483649, 4294967296, False, True),
    (1010, 3, 78, 1009, False, True),
    (7, 0, 64, 101, False, True),
    (2, 7, 39, 251, False, True),
    (2, 7, 38, 251, False, False),
    (2, 7, 39, 1, False, False),
    (2, 7, 39, 251, True, True),
    (3, 5, 55, 4294967297, False, False),
    (1, 2147483617, 2147483649, 4294967296, False, True),
    (1, 2147483618, 2147483650, 4294967296, False, False),
]
source = ['import std/io']
expected = []
for x, lo, hi, m, reverse, _ in cases:
    index = '@as(i64, @intCast(i))'
    product = index + ' * a.acc' if reverse else 'a.acc * ' + index
    source.append(f'''
capture {{ acc: {x}[i64] }}
! as a |> for({lo}..{hi})
    ! each i |> captured {{ acc: @rem({product}, {m}) }}
| captured r |> std/io:print.ln("{{{{ r.acc:d }}}}")''')
    for i in range(lo, hi):
        y = x * i
        assert -(1 << 63) <= y < (1 << 63)
        x = abs(y) % m * (-1 if y < 0 else 1)
    expected.append(str(x))
# A shifted factor must keep its original index expression.
source.append('''
capture { acc: 2[i64] }
! as a |> for(7..39)
    ! each i |> captured { acc: @rem(a.acc * @as(i64, @intCast(i + 1)), 251) }
| captured r |> std/io:print.ln("{{ r.acc:d }}")''')
x = 2
for i in range(7, 39):
    x = x * (i + 1) % 251
expected.append(str(x))
Path('input.k').write_text('\n'.join(source) + '\n')
Path('expected').write_text('\n'.join(expected) + '\n')
folds = sum(ok and hi-lo <= 4096 for _, lo, hi, _, _, ok in cases)
# One long product is divisible by both primes, even though their product
# is larger than the upper bound. The rest retain the lane implementation.
Path('folds').write_text(str(folds + 1))
Path('count').write_text(str(sum(case[-1] for case in cases) - folds - 1))
PY
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
diff -u expected actual
test "$(grep -c 'var __koru_product_lanes' output_emitted.zig)" = "$(cat count)"
test "$(grep -c 'var __koru_product_acc: u64 = @abs(__koru_product_seed)' output_emitted.zig)" = "$(cat count)"
test "$(grep -c 'const __koru_product_factor:' output_emitted.zig)" = "$(cat folds)"

# Two nonzero products with different moduli. Observe both answers and
# cross the sign boundary with runtime input.
cat >input.k <<'KORU'
import std/io
pub tor to-int { s: string } -> i64
to-int = capture { n: 0[i64] }
! as zz |> for(s)
    ! each ch |> captured { n: zz.n * 10 + (ch - 48) }
| captured r -> r.n

pub tor first { seed: i64 } -> i64
first = capture { acc: seed }
! as a |> for(101..4197)
    ! each i |> captured { acc: @rem(a.acc * @as(i64, @intCast(i)), 1000000007) }
| captured r -> r.acc

pub tor second { seed: i64 } -> i64
second = capture { acc: seed }
! as a |> for(101..3172)
    ! each i |> captured { acc: @rem(a.acc * @as(i64, @intCast(i)), 998244353) }
| captured r -> r.acc

std/io:read-lines()
! line l |> to-int(s: l): v |> first(seed: v - 5000000000): x |> second(seed: x): p |> std/io:print.ln("{{ v:d }} {{ x:d }} {{ p:d }}")
| done _ |> _
| failed _ |> _
KORU
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
test "$(grep -c 'const __koru_product_factor:' output_emitted.zig)" = 2
printf '4999999999\n5000000000\n5000000001\n' >seeds
./output <seeds >actual
cat >expected <<'EXPECTED'
4999999999 -428830681 -909650705
5000000000 0 0
5000000001 428830681 909650705
EXPECTED
diff -u expected actual
KORU_COLLAPSE_OFF=1 "$root/backend" output
./output <seeds >actual
diff -u expected actual

# The range supplies one 5003. The first call must supply the other.
# Keep the intermediate observable on both paths.
sed -e 's/1000000007/25060027/' -e 's/101\.\.3172/101..5101/' -e 's/998244353/25030009/' input.k >square.k
cp square.k input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
grep -q 'const __koru_product_needed: i64 = 5003;' output_emitted.zig
printf '5000000001\n5000005003\n5000005009\n4999994997\n' >seeds
./output <seeds >actual
cat >expected <<'EXPECTED'
5000000001 1030198 2091254
5000005003 16775059 0
5000005009 22956247 12547524
4999994997 -16775059 0
EXPECTED
diff -u expected actual
KORU_COLLAPSE_OFF=1 "$root/backend" output
./output <seeds >actual
diff -u expected actual
