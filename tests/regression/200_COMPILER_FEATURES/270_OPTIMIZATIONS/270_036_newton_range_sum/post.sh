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
