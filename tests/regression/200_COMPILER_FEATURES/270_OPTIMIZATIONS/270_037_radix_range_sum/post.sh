#!/bin/bash
set -eu
test "$(./output)" = 2922
grep -q 'const __koru_digit_sum:' output_emitted.zig
# The optimizer is part of the compiled Koru pipeline. An equivalent
# shortcut hidden in the emitter would pass the output check above.
grep -Fq 'reduce_radix_sum_event.handler(' backend_output_emitted.zig
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# Compare against ordinary repeated division. Exercise partial cycles,
# both addition orders, and the largest exclusive u32 endpoint.
python3 - "$root/input.k" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
decl, loop = source.split('capture { acc:')
loop = 'capture { acc:' + loop
program = ['import std/io']
expected = []
for b in (2, 3, 7, 10, 16, 257):
    fn = decl.replace('import std/io', '').replace('7', str(b))
    if b % 2 == 0:
        fn = fn.replace(f'@rem(n, {b}) + v', f'v + @rem(n, {b})')
    program.append(fn)
    for lo, hi in [(0, 1), (0, b), (b-1, b+1), (b*b-2, b*b+3),
                   (4294967277, 4294967295)]:
        total = 0
        for n in range(lo, hi):
            while n:
                n, digit = divmod(n, b)
                total += digit
        seed = 2**63 - 1 - total if lo == b-1 else -11
        program.append(loop.replace('sum7', f'sum{b}').replace('41..358', f'{lo}..{hi}')
                           .replace('-11[i64]', f'{seed}[i64]'))
        expected.append(str(seed + total))
Path('input.k').write_text('\n'.join(program))
Path('expected').write_text('\n'.join(expected) + '\n')
Path('count').write_text(str(len(expected)))
PY
build() {
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
}
build
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_digit_sum:' output_emitted.zig)" = "$(cat count)"

# The threshold, quotient and digit must agree. The recursive result
# must contribute exactly once, and the outer update must be a sum.
refuse() {
    sed "$1" "$root/input.k" >input.k
    build
    if grep -q '__koru_digit_sum' output_emitted.zig; then exit 1; fi
    test "$(./output)" = "$2"
}
refuse 's/n < 7/n < 8/' 3054
refuse 's/@divTrunc(n, 7)/@divTrunc(n, 8)/' 2713
refuse 's/@rem(n, 7)/@rem(n, 8)/' 3345
refuse 's/+ v$/+ v + v/' 7052
refuse 's/a.acc + d/a.acc - d/' -2944

# A read-only capture field selects between two reductions. A changing
# accumulator or index cannot be tested just once.
python3 - "$root/input.k" <<'PY'
from pathlib import Path
import sys
decl = Path(sys.argv[1]).read_text().split('capture {')[0]
program = [decl, decl.replace('import std/io', '').replace('7', '3')]
expected = []
def digits(n, b):
    return n if n < b else n % b + digits(n // b, b)
for field, mode, end in [('a.mode', 0, 358), ('a.mode', 1, 358),
                         ('a.acc', 0, 358), ('a.mode', 1, 41)]:
    program.append(f'''
capture {{ acc: -11[i64], mode: {mode}[i64] }}
! as a |> for(41..{end})
    ! each i |> if({field} < 1)
        | then |> sum7(n: @as(i64, @intCast(i))): d |> captured {{ acc: a.acc + d }}
        | else |> sum3(n: @as(i64, @intCast(i))): e |> captured {{ acc: a.acc + e }}
| captured r |> std/io:print.ln("{{{{ r.acc:d }}}}")''')
    acc = -11
    for i in range(41, end):
        acc += digits(i, 7 if (mode if field == 'a.mode' else acc) < 1 else 3)
    expected.append(str(acc))
Path('input.k').write_text('\n'.join(program))
Path('expected').write_text('\n'.join(expected) + '\n')
PY
build
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_selected_sum:' output_emitted.zig)" = 2
