#!/usr/bin/env bash
set -euo pipefail
lib=$(lean +leanprover/lean4:v4.25.0 --print-prefix)/lib/lean
args=(output_emitted.zig .zig-cache/o/*/koru_llvm_twice.o
      .zig-cache/o/*/koru_mlir_twice.mlir.o .zig-cache/o/*/koru_lean_twice{.init,}.o
      -lc -L"$lib" -rpath "$lib" -lleanshared)
report=$(zig test "${args[@]}" .zig-cache/o/*/koru_c_twice.o 2>&1) || { echo "$report" >&2; exit 1; }
grep -Fq 'equivalent twice zig lean c llvm mlir...OK' <<<"$report"
# Keep the generated test fixed. Change only the linked C implementation.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed 's/return value \* 2;/return value == 128 ? 257 : value * 2;/' \
    .zig-cache/koru-c/koru_c_twice.c >"$work/bad.c"
"${KORU_CC_ORACLE:-cc}" -O -c "$work/bad.c" -o "$work/bad.o"
if zig test "${args[@]}" "$work/bad.o" >"$work/log" 2>&1; then
    echo 'C disagreement was missed at 128' >&2
    exit 1
fi
grep -Fq 'expect(zc128 == c128)' "$work/log" || { cat "$work/log" >&2; exit 1; }
