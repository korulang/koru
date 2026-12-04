#!/bin/bash
set -u

fail() {
    echo "FAIL: $1"
    exit 1
}

[ -f backend_output_emitted.zig ] || fail "backend_output_emitted.zig missing"
[ -f output_emitted.zig ] || fail "output_emitted.zig missing"

if grep -q '@import("koru_parser")' backend_output_emitted.zig output_emitted.zig; then
    fail 'runtime host code emits @import("koru_parser"); the canonical compiler-parser import is @import("parser")'
fi

if ! grep -q '@import("parser")' backend_output_emitted.zig; then
    fail 'backend_output_emitted.zig does not use the canonical parser module spelling'
fi

if grep -q 'addImport("koru_parser"' build_output.zig 2>/dev/null; then
    fail 'output build table still owns a second koru_parser module alias'
fi

echo 'PASS: runtime parser import has one canonical spelling'
exit 0
