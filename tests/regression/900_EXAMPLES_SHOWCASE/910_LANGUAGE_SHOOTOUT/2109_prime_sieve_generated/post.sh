#!/usr/bin/env bash
set -eu
# The golden count checks the full sieve. Check every dense tail mask too,
# including strides skipped by the sieve because they are composite.
python3 - <<'PY'
from pathlib import Path
import re

source = Path("output_emitted.zig").read_text()
markers = list(re.finditer(r"fn __mm_\d+_\d+_(\d+)\(.*?\n\}", source, re.S))
assert markers, "no dense markers generated"
for match in markers:
    stride = int(match[1])
    body = match[0]
    assert "%" not in body, f"runtime remainder in dense marker {stride}"
    table = re.search(r"const wm = .*?\{([^}]+)\}", body)[1]
    masks = [int(x, 16) for x in re.findall(r"0x[0-9a-fA-F]+", table)]
    assert len(masks) == stride
    for word, mask in enumerate(masks):
        expected = sum(1 << bit for bit in range(64)
                       if (2 * (64 * word + bit) + 1) % stride == 0)
        assert mask == expected, (stride, word, mask, expected)
PY
