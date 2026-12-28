#!/usr/bin/env bash
set -eu
python3 - <<'PY'
import os
import re
import subprocess
from pathlib import Path

# A heap-backed writer can produce identical bytes. Check that the emitted
# program reserves the buffers and writer states at their respective sites.
zig = Path("output_emitted.zig").read_text()
for size in (8, 1024, 16384):
    assert re.search(rf"threadlocal var \w+: \[{size}\]u8", zig), size
assert len(re.findall(r"threadlocal var \w+: .*BufferedOutput", zig)) == 3
assert "koru_allocator().create(BufferedOutput)" not in zig
assert "koru_allocator().destroy(w)" not in zig

# Cross multiple buffer boundaries and check every byte, including the
# ordering at explicit flush, automatic drains and the final short write.
p = subprocess.run(["./output"], capture_output=True, check=True, timeout=15)
expected = b"immediate-prefix-flushed\n"
expected += b"123456789-BufferedOutputBusyx!\n" * 2
expected += b"".join(b"row %d\n" % i for i in range(20000))
expected += b"tail-finished\n"
assert not p.stderr, p.stderr
assert p.stdout == expected, (len(p.stdout), p.stdout[:80], p.stdout[-80:])

# The explicit flush sees a broken pipe. Finish must release the writer
# and preserve that failure, even though the caller already handled it.
r, w = os.pipe()
os.close(r)
with os.fdopen(w, "wb") as pipe:
    p = subprocess.run(["./output"], stdout=pipe, stderr=subprocess.PIPE, check=True, timeout=15)
assert p.stderr == b"BrokenPipe\nfinish failed\n", p.stderr
PY
