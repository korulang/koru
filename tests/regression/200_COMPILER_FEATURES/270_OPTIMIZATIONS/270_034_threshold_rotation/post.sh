#!/bin/bash
set -eu
test "$(./output)" = "$(printf '20\n80')"
test "$(grep -c 'const __koru_turn_cross' output_emitted.zig)" = 2

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# Use the scalar definition as the oracle, including equality at either
# boundary, a final-step crossing, and an initial value far outside the band.
python3 - <<'PY'
import operator
from pathlib import Path

source = ['import std/io']
expected = []
for op, compare in [('<', operator.lt), ('<=', operator.le),
                    ('>', operator.gt), ('>=', operator.ge)]:
    for moving in (False, True):
        rhs = '@as(i64, @intCast(i))' if moving else '5'
        for x, count in [(5, 1), (5, 97), (-16, 3), (26, 3),
                         (-9223372036854775807, 33), (9223372036854775807, 33)]:
            up, down = ('+ 7', '- 9') if op[0] == '<' else ('- 9', '+ 7')
            source.append(f'''
capture {{ x: {x}[i64] }}
! as s |> for(5..{5+count})
    ! each i |> if(s.x {op} {rhs})
        | then |> captured {{ x: s.x {up} }}
        | else |> captured {{ x: s.x {down} }}
| captured r |> std/io:print.ln("{{{{ r.x:d }}}}")''')
            for i in range(5, 5 + count):
                x += 7 if compare(x, i if moving else 5) == (op[0] == '<') else -9
            expected.append(str(x))
Path('input.k').write_text('\n'.join(source) + '\n')
Path('expected').write_text('\n'.join(expected) + '\n')
PY
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_turn_cross' output_emitted.zig)" = 48

# Extra writes are observable. An increment matching the threshold's speed
# never crosses from below. Neither case admits the two-sided rotation.
sed -e 's/-57\[i64\]/-57[i64], hits: 0[i64]/' \
    -e 's/state.value + 7/state.value + 7, hits: state.hits + 1/' \
    -e 's/result.value:d/result.hits:d/' \
    -e 's/a.value + 5/a.value + 1/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_turn_cross' output_emitted.zig; then exit 1; fi
x=-57 hits=0 y=53
for ((i=3; i<104; i++)); do
    if ((x < 17)); then x=$((x+7)); hits=$((hits+1)); else x=$((x-11)); fi
done
for ((i=4; i<83; i++)); do y=$((y > i ? y-3 : y+1)); done
test "$(./output)" = "$(printf '%d\n%d' "$hits" "$y")"
