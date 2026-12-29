#!/bin/bash
set -eu
python3 - <<'PY'
from pathlib import Path
import re

code = Path("output_emitted.zig").read_text()
def event(name):
    body = code.split("pub const " + name + "_event = struct {", 1)[1]
    return re.split(r"\n *(?:pub const \w+_event = struct|// >>> FLOW:)", body, maxsplit=1)[0]

for name in ("pair", "separate"):
    ops = re.findall(r"(spawnWg|waitAndWork)\(&__koru_par_wg_(\w+)", event(name))
    assert ops == [(op, slot) for op in ("spawnWg", "waitAndWork") for slot in ("a", "b")], ops
for name in ("opaque_read", "local"):
    assert "len_event.handler(" in event(name), name
for name in ("write_one", "opaque_read"):
    assert "append_event.handler(" in event(name), name
assert "append_event.handlerPrivate(" in event("local")
assert event("rebuild").count("append_event.handlerPrivate(") == 2
entry, private = event("append").split("pub fn handlerPrivate(", 1)
assert "__koru_lockscope.m.lock();" in entry
assert "__koru_lockscope" not in private
assert "defer __koru_lockscope.m.unlock();" in entry
PY
actual=$(./output)
size=$(wc -c < input.k | tr -d ' ')
[[ "$actual" == $'2 AB\n1\n2\n'"$size" || "$actual" == $'2 BA\n1\n2\n'"$size" ]] || { echo "Unexpected results: $actual"; exit 1; }
