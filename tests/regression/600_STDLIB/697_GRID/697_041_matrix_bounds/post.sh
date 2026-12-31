#!/bin/bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# An emitted panel may sit behind a permanently false guard. Each product
# is called once, so count actual entries before the reduction loop starts.
sed '/var __koru_panel_k: usize = 0;/i\
    @import("std").debug.print("panel\\n", .{});
' output_emitted.zig > "$work/check.zig"
zig build-exe "$work/check.zig" -lc -O ReleaseSafe -femit-bin="$work/product"
"$work/product" > "$work/cells" 2> "$work/entries"
python3 - "$work" <<'PY'
from pathlib import Path
import struct
import sys

work = Path(sys.argv[1])
def f32(x):
    return struct.unpack('f', struct.pack('f', x))[0]

def bits(x):
    return struct.unpack('i', struct.pack('f', x))[0]

n = 17
cells = (work / 'cells').read_text().splitlines()
if len(cells) != n*n:
    sys.exit(f"expected {n*n} cells, got {len(cells)}")
for index, line in enumerate(cells):
    i, j = divmod(index, n)
    value = 0.0
    for k in range(n):
        a = f32((i + k + 1) / 13)
        b = f32((2*k + j + 1) / 17)
        value = f32(value + f32(a * b))
    expected = (bits(value if i < 10 else 17), bits(value if i >= 6 else 17), bits(value))
    actual = tuple(map(int, line.split()))
    if actual != expected:
        sys.exit(f"cell ({i}, {j}) expected {expected}, got {actual}")

entries = (work / 'entries').read_text().splitlines()
if entries != ['panel'] * 3:
    sys.exit(f"expected all three products to enter the blocked loop, got {entries}")
PY
