#!/usr/bin/env bash
set -eu
python3 - <<'PY'
import os
import subprocess

# Cross multiple buffer boundaries and check every byte, including the
# ordering at explicit flush, automatic drains and the final short write.
p = subprocess.run(["./output"], capture_output=True, check=True, timeout=15)
expected = b"immediate-prefix-flushed\n"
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
