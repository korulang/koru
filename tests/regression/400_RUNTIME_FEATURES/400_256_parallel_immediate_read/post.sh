#!/bin/bash
set -eu
actual=$(./output)
[[ "$actual" == $'19\n25\n22' ]] || { echo "Unexpected results: $actual"; exit 1; }
python3 - <<'PY'
from pathlib import Path
import re

code = Path("output_emitted.zig").read_text()
for name, slots in [("chain", []), ("split", ["b", "c"]), ("independent", ["n", "other"])]:
    body = code.split("pub const " + name + "_event = struct {", 1)[1].split("\n    };", 1)[0]
    ops = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", body)
    assert ops == [(op, slot) for op in ("spawnWg", "waitAndWork") for slot in slots], (name, ops)
    if name == "chain":
        assert "__koru_par_" not in body
PY
