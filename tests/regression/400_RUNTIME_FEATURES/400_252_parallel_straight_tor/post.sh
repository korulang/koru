#!/bin/bash
set -eu
# A serial lowering also computes the right numbers. Check each handler separately.
actual=$(./output)
[[ "$actual" == $'102020103030\n102020103030\n102020103030\n102020103030\n6031' ]] || {
    echo "Unexpected results: $actual"
    exit 1
}
python3 - <<'PY'
from pathlib import Path
import re

code = Path("output_emitted.zig").read_text()
def body(name):
    return code.split("pub const " + name + "_event = struct {", 1)[1].split("\n    };", 1)[0]

for name in ("serial", "plain", "arm", "straight", "dependent"):
    block = body(name)
    if name in ("serial", "plain"):
        assert "__koru_par_" not in block, name
        assert re.findall(r'(\w+)_event.handler\(', block) == ["begin", "alpha", "beta", "gamma", "combine"], name
        continue

    # A selective wait must precede the argument copy, leaving beta outstanding.
    events = re.findall(
        r'spawnWg\(&__koru_par_wg_\w+|waitAndWork\(&__koru_par_wg_\w+'
        r'|const __koru_par_in_third:|combine_event\.handler|return third', block)
    spawn = ["spawnWg(&__koru_par_wg_" + s for s in ("first", "second", "third")]
    wait = ["waitAndWork(&__koru_par_wg_" + s for s in ("first", "second", "third")]
    copy = ["const __koru_par_in_third:"]
    if name == "dependent":
        expected = spawn[:2] + wait[:1] + copy + spawn[2:] + wait[1:] + ["return third"]
    else:
        expected = spawn[:2] + copy + spawn[2:] + wait + ["combine_event.handler"]
    assert events == expected, (name, events)
PY
