#!/bin/bash
set -eu
# A scalar fallback can compute the same answer. Require the tiled lowering.
for grid in c d e f; do
    grep -F "__koru_grid_${grid}.v[" output_emitted.zig | grep -Fq '= __koru_acc[' || {
        echo "missing blocked matrix stores for $grid"
        exit 1
    }
done
grep -Fq 'inline for (.{ 4, 3, 2 })' output_emitted.zig
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
zig build-exe output_emitted.zig -lc -O ReleaseSafe -femit-bin="$work/product"
"$work/product" > "$work/cells"
python3 - "$work/cells" <<'PY'
import struct
import sys

def f32(value):
    return struct.unpack('f', struct.pack('f', value))[0]

with open(sys.argv[1]) as stream:
    cells = [tuple(map(int, line.split())) for line in stream]
n = 129
if len(cells) != n * n:
    sys.exit(f"expected {n*n} cells, got {len(cells)}")

def bits(value):
    return struct.unpack('i', struct.pack('f', value))[0]

for index, actual in enumerate(cells):
    i, j = divmod(index, n)
    value = 0.0
    for k in range(n):
        a = f32((i + k + 1) / 13)
        b = f32((2 * k + j + 1) / 17)
        value = f32(value + f32(a * b))
    whole = bits(value)
    part = whole if 1 <= i < 7 or 9 <= i < 12 or i == 128 else bits(17.0)
    expected = (part, part, whole, whole)
    if actual != expected:
        sys.exit(f"cell ({i}, {j}) expected bits {expected}, got {actual}")
PY
