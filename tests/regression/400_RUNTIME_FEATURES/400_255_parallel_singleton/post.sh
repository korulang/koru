#!/bin/bash
set -eu
actual=$(./output)
[[ "$actual" == $'8\n16\n49' ]] || { echo "Unexpected results: $actual"; exit 1; }
python3 - <<'PY'
from pathlib import Path
import re
code = Path("output_emitted.zig").read_text()
def handler(name):
    return code.split("pub const " + name + "_event = struct {", 1)[1].split("\n    };", 1)[0]

# Only dispatch changes. The proc can still be reached concurrently in mixed.
assert "__koru_lockscope.m.lock();" in handler("inc")
for name in ("lone", "barrier", "mixed"):
    body = handler(name)
    assert "const a = main_module.inc_event.handler(" in body and "__koru_par_wg_a" not in body, name
    slots = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", body)
    expected = [("spawnWg", "c"), ("spawnWg", "d"), ("waitAndWork", "c"), ("waitAndWork", "d")]
    assert slots == (expected if name == "mixed" else []), (name, slots)
PY
