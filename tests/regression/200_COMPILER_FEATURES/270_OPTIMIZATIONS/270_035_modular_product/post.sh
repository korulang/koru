#!/bin/bash
set -eu
test "$(./output)" = 597
grep -q 'var __koru_product_lanes' output_emitted.zig

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# Check every tail length with a non-unit seed. Also exercise signed and
# out-of-range seeds, zero factors, reversed operands, and both width guards.
python3 - <<'PY'
from pathlib import Path

cases = [(37, 11, 75+t, 1000000007, False, True) for t in range(16)]
cases += [
    (-13, 3, 78, 1009, False, True),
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
Path('count').write_text(str(sum(case[-1] for case in cases)))
PY
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
diff -u expected actual
test "$(grep -c 'var __koru_product_lanes' output_emitted.zig)" = "$(cat count)"
