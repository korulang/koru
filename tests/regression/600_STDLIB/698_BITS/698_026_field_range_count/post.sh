#!/bin/bash
set -eu
python3 - <<'PY'
import subprocess
lines = subprocess.check_output(['./output']).splitlines()
assert len(lines) == 193 * 194 // 2
values = iter(lines)
for start in range(193):
    for stop in range(start, 193):
        actual = int(next(values))
        expected = sum(i % 3 != 0 for i in range(start, stop))
        assert actual == expected, (start, stop, actual, expected)
PY
# The boundary fragments must not be lowered to per-bit loops.
if grep -Eq 'for \(lo\.\.head_end\)|for \(w1 << 6 \.\. hi\)' output_emitted.zig; then
    echo 'scalar boundary loop remains' >&2
    exit 1
fi
