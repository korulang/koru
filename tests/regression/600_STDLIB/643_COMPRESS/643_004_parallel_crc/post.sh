#!/bin/bash
set -eu
python3 - <<'PY'
import re
import subprocess
import zlib
from pathlib import Path

code = Path("output_emitted.zig").read_text()
def event(name):
    body = code.split("pub const " + name + "_event = struct {", 1)[1]
    return re.split(r"\n *(?:pub const \w+_event = struct|// >>> FLOW:)", body, maxsplit=1)[0]

block = b"0123456789abcdef" * 4
want = [zlib.crc32(b"123456789"), zlib.crc32(block) + 3 * zlib.crc32(block + b"A")]
got = list(map(int, subprocess.check_output(["./output"]).splitlines()))
assert got == want, (got, want)
ops = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", event("pair"))
assert ops == [(op, slot) for op in ("spawnWg", "waitAndWork") for slot in "abc"], ops
assert "__koru_lockscope.m.lock();" in event("seed")
assert "__koru_lockscope" not in event("crc32"), "CRC calls still serialize"
PY
