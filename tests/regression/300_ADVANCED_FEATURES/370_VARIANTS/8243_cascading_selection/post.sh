#!/usr/bin/env bash
set -euo pipefail
# Check the declaration too. A bare comptime call alone cannot prove it is branchless.
python3 - <<'PY'
import json
from pathlib import Path

items = json.loads(Path("program.ast.json").read_text())["items"]
build, = (m for item in items if (m := item.get("module_decl", {})).get("logical_name") == "std.build")
variants, = (e for item in build["items"] if (e := item.get("event_decl", {})).get("path", {}).get("segments") == ["variants"])
assert variants["branches"] == [], variants["branches"]
PY
active=$(koruc input.k --build=fast glance --app 2>&1)
grep -Fq 'build selects input:ping → |zig[alt]' <<<"$active"
grep -Fq 'build selects input:pong → |zig' <<<"$active"
grep -Fq 'build selects input:third → |zig[alt]' <<<"$active"
grep -Fq 'build selects input:fourth → |zig[global]' <<<"$active"
test "$(grep -c 'build selects' <<<"$active")" -eq 4
other=$(koruc input.k glance --app 2>&1)
if grep -Fq 'build selects' <<<"$other"; then echo "$other"; exit 1; fi
test ! -s .zig-cache/koru-links
deps=$(koruc input.k deps --build=fast 2>&1)
if grep -Fq never-install-this <<<"$deps"; then echo "$deps"; exit 1; fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# A second equally specific winner must be rejected even across blocks.
sed 's/"input:pong": "zig"/"input:ping": "zig"/' input.k > "$work/input.k"
if koruc "$work/input.k" --build=fast glance --app >"$work/log" 2>&1; then exit 1; fi
grep -Fq 'incompatible build selections for input:ping' "$work/log"
sed 's/"missing", "zig\[alt\]", "zig"/"missing"/' input.k > "$work/input.k"
if koruc "$work/input.k" --build=fast glance --app >"$work/log" 2>&1; then exit 1; fi
grep -Fq 'no declared, supported preference' "$work/log"

# An inactive rule must not affect either inspection or compilation.
sed 's/"input:pong": "zig"/"input:typo": "zig"/' input.k > "$work/input.k"
koruc "$work/input.k" glance --app >"$work/log" 2>&1
for mode in glance compile; do
    args=()
    if [[ $mode == glance ]]; then args=(glance --app); fi
    if (cd "$work" && koruc input.k --build=fast "${args[@]}") >"$work/log" 2>&1; then exit 1; fi
    grep -Fq "std/build:variants 'input:typo': unknown tor" "$work/log" || { cat "$work/log"; exit 1; }
done

# Swapping blocks preserves the winners.
python3 - "$work/input.k" <<'PY'
import re, sys
from pathlib import Path
text = Path("input.k").read_text()
one, two = re.finditer(r"(?ms)^\[build\(fast\)\].*?^}$", text)
swapped = text[:one.start()] + two[0] + text[one.end():two.start()] + one[0] + text[two.end():]
Path(sys.argv[1]).write_text(swapped)
PY
reversed=$(koruc "$work/input.k" --build=fast glance --app 2>&1)
diff -u <(grep 'build selects' <<<"$active" | sort) <(grep 'build selects' <<<"$reversed" | sort)
