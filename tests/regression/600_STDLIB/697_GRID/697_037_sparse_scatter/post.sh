#!/bin/bash
set -eu
# Only the two independent swap columns qualify.
[[ "$(grep -c 'if (__koru_gwg' output_emitted.zig)" == 2 ]]
grep -q 'if (__koru_gwg0) {' output_emitted.zig
grep -q 'if (__koru_gwg1) {' output_emitted.zig
# Keep guards separate from their scalar payloads so LLVM can skip both
# the load and the store when the condition is false.
grep -q '__koru_gwg0: bool' output_emitted.zig
grep -q '__koru_gwv0: i64' output_emitted.zig
zig build-exe output_emitted.zig -lc -O ReleaseFast -femit-bin=grid-check
trap 'rm -f grid-check' EXIT
[[ "$(./grid-check)" == "7 3 2 7" ]]

# The release build may group scattered fields, keeping the other columns
# addressable independently. An explicitly columnar grid must stay columnar.
release_output="$PWD/output_release_emitted.zig"
rm -f "$release_output"
work=$(mktemp -d)
trap 'rm -rf "$work"; rm -f grid-check' EXIT
(
cd "$work"
cat >input.k <<'KORU'
import std/io
import std/store
import std/grid
std/store:new(points, capacity: 16) { cell: i64, x: i64 }
std/grid:new(g, size: 4096) { a: 1[i64], b: 2[i64], c: 3[i64], d: 4[i64], e: 5[i64] }
[layout(column)]std/grid:new(h, size: 4096) { a: 1[i64], b: 2[i64], c: 3[i64], d: 4[i64], e: 5[i64] }
tor scatter {}
scatter = std/store:query(points)
! query p |> std/grid:stored { g[p.cell].a: g[p.cell].b, g[p.cell].b: g[p.cell].a + p.x, g[p.cell].c: g[p.cell].c + p.x, g[p.cell].d: g[p.cell].e }
tor control {}
control = std/store:query(points)
! query p |> std/grid:stored { h[p.cell].a: h[p.cell].b, h[p.cell].b: h[p.cell].a + p.x, h[p.cell].c: h[p.cell].c + p.x, h[p.cell].d: h[p.cell].e }
std/store:insert(points) { cell: 4095, x: 7 }
std/store:insert(points) { cell: 4095, x: 11 }
scatter()
control()
std/io:print.ln("{{ g[4095].a:d }} {{ g[4095].b:d }} {{ g[4095].c:d }} {{ g[4095].d:d }} {{ g[4095].e:d }} {{ h[4095].a:d }} {{ g[0].a:d }}")
KORU
koruc build --release=fast --compile-mem-mb=8192 input.k
[[ "$(./a.out)" == "8 13 21 5 5 8 1" ]]
[[ $(grep -c '__koru_cluster: \[' output_emitted.zig) == 1 ]]
grep -q '__koru_grid_g.__koru_cluster' output_emitted.zig
grep -q '__koru_grid_h.a)' output_emitted.zig
cp output_emitted.zig "$release_output"
)
