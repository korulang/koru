#!/usr/bin/env bash
set -euo pipefail
# The executable checks the real producer. Zig test checks its substituted
# value with the same linked C and Lean implementations.
lib=$(lean +leanprover/lean4:v4.25.0 --print-prefix)/lib/lean
report=$(zig test output_emitted.zig .zig-cache/o/*/koru_lean_twice{.init,}.o \
  .zig-cache/o/*/koru_c_twice.o -lc -L"$lib" -rpath "$lib" -lleanshared 2>&1) || { echo "$report" >&2; exit 1; }
# A successful discovery-only run must not count as executing the clone.
grep -Fq "Linked C and Lean handler in a test clone...OK" <<<"$report" || { echo "$report" >&2; exit 1; }
