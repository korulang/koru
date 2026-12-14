#!/usr/bin/env bash
# Both emitters must see the same decisions, in order, with no extra marks.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp input.k expected.txt expected_comptime.txt "$work/"
grep -h '^\[witness\]' backend.out backend.err >"$work/zig.marks"
diff -u expected_comptime.txt "$work/zig.marks"
cd "$work"
koruc input.k --lang=c >c.log 2>&1 || { cat c.log >&2; exit 1; }
grep -h '^\[witness\]' c.log >c.marks
diff -u zig.marks c.marks
if [[ -n "${KORU_CC_ORACLE:-}" ]]; then
    "$KORU_CC_ORACLE" -O -fstruct-passing output_emitted.c -o program
else
    cc -std=c99 output_emitted.c -o program
fi
./program >actual.txt
diff -u expected.txt actual.txt
