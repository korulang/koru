#!/usr/bin/env bash
set -eu
python3 - <<'PY'
import subprocess
import sys
from pathlib import Path

p = subprocess.run(["./output"], capture_output=True, check=True, timeout=10)
word = (0x01020304).to_bytes(4, sys.byteorder)
expected = b"B\0\xff" + word + b"xy!" + word + b"\nlen=10 xy\n"
expected += b"B" + bytes(6) + b"!" + bytes(4) + b"\nlen=8 \n"
assert p.stdout == expected and not p.stderr, p

# The generic formatter would produce the same bytes. Only the mixed
# decimal template should still need it. The scratch is a caller-frame
# `var` per site (bind-suffixed — one pipeline can hold several sites),
# never a shared threadlocal.
zig = Path("output_emitted.zig").read_text()
assert "threadlocal var __buf" not in zig
calls = [s for s in zig.splitlines() if "fmt.bufPrint(&__fmt_buf_" in s]
assert len(calls) == 1 and '"len={d} {s}"' in calls[0], calls
PY
