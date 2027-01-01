#!/bin/bash
set -eu
# The checksum also passes when all eight trees are built. Check placement.
python3 - <<'PY'
from pathlib import Path
code = Path("output_emitted.zig").read_text()
sites = [
    "const t = main_module.build_event.handler(",
    "const c = main_module.sum_event.handler(",
    "for (0..8) |",
    "__koru_assign(&g.acc, g.acc + c);",
    "main_module.dispose_Node_event.handler(",
]
for site in sites:
    if code.count(site) != 1:
        raise SystemExit(f"expected exactly one {site}")
positions = [code.index(site) for site in sites]
if positions != sorted(positions):
    raise SystemExit("expected build and sum before the loop and disposal afterwards")
if "}" not in code[positions[-2]:positions[-1]]:
    raise SystemExit("disposal must be outside the loop")
PY
