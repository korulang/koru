#!/bin/bash
set -eu
python3 - <<'PY'
import subprocess
lines = subprocess.check_output(['./output']).splitlines()
assert len(lines) == 3 * 193 * 194 // 2
values = iter(lines)
zeros = [0]
for i in range(4288):
    zeros.append(zeros[-1] + (i % 3 != 0))
for offset in (0, 2048, 4096):
    for start in range(193):
        for stop in range(start, 193):
            actual = int(next(values))
            expected = zeros[stop + offset] - zeros[start]
            assert actual == expected, (start, stop + offset, actual, expected)
PY
# The boundary fragments must not be lowered to per-bit loops.
if grep -Eq 'for \(lo\.\.head_end\)|for \(w1 << 6 \.\. hi\)' output_emitted.zig; then
    echo 'scalar boundary loop remains' >&2
    exit 1
fi
# Variable widths must retain the wide scan and its short-range guard.
grep -Fq 'if (hi - lo >= 32 * 64)' output_emitted.zig
grep -Fq 'sums += @popCount(bytes)' output_emitted.zig
# A scalar set must touch just the target byte on little-endian targets.
grep -Fq 'sliceAsBytes(f.data)[i >> 3] |=' output_emitted.zig
