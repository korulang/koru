#!/bin/bash
set -eu
python3 - <<'PY'
from pathlib import Path
import re

code = Path("output_emitted.zig").read_text()
def event(name):
    return code.split("pub const " + name + "_event = struct {", 1)[1].split("\n    };", 1)[0]

for name in ("pair", "separate"):
    ops = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", event(name))
    assert ops == [(op, slot) for op in ("spawnWg", "waitAndWork") for slot in ("a", "b")], ops
assert "append_event.handler(" in event("write_one")
assert "__koru_lockscope.m.lock();" in event("append")
assert "defer __koru_lockscope.m.unlock();" in event("append")
PY
actual=$(./output)
[[ "$actual" == $'2 AB\n2' || "$actual" == $'2 BA\n2' ]] || { echo "Unexpected results: $actual"; exit 1; }
