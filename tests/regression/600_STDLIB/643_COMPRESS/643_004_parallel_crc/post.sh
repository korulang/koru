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
want.append(zlib.crc32(b"123456789"))
want.append(sum(k * zlib.crc32(v) for k, v in zip((1, 3, 5, 7), (b"g", b"c", b"k", b"o"))))
got = list(map(int, subprocess.check_output(["./output"]).splitlines()))
assert got == want, (got, want)
ops = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", event("pair"))
assert ops == [(op, slot) for op in ("spawnWg", "waitAndWork") for slot in "abc"], ops
guards = re.findall(r"if \((.*)__koru_par_depth < __koru_par_DEPTH_CAP and __koru_par_fork_ok\(\)\)", event("pair"))
assert guards == ["__koru_par_in_a.data.len >= 163840 and ", "__koru_par_in_b.data.len >= 163840 and ", ""], guards
assert "__koru_lockscope.m.lock();" in event("seed")
assert "__koru_lockscope" not in event("crc32"), "CRC calls still serialize"
finish = event("finish")
assert "__koru_par_wg_b" not in finish
assert finish.index("spawnWg(") < finish.index("const b = koru_std.koru_compress.crc32_event.handler(") < finish.index("waitAndWork(")
batch = event("par")
assert batch.count("spawnWg(") == batch.count("waitAndWork(") == 1, "expected one shared batch join"
assert batch.index("spawnWg(") < batch.index(".handler(&__v)") < batch.index("waitAndWork(")
PY
