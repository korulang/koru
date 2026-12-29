#!/bin/bash
set -eu
# Automatic fusion is enabled only for the release=fast backend.
release_output="$PWD/output_release_emitted.zig"
rm -f "$release_output"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp input.k "$work/"
cd "$work"
koruc build --release=fast --compile-mem-mb=8192 input.k
# The observed store stays ordered. Only the two adjacent row updates fuse.
[[ $(grep -c 'const __koru_sweep_chunk =' output_emitted.zig) == 1 ]]
[[ $(grep -c 'fused into preceding sweep' output_emitted.zig) == 1 ]]
grep -q 'const __width = @min(32,' output_emitted.zig
# 524289 rows leave an uneven partition. Sum 2*(i+1) over the entire store.
[[ "$(./a.out)" == $'seen 5\nseen 9\nseen 6\nseen 10\n274879479810' ]]
cp output_emitted.zig "$release_output"

# A repeated scan can keep one row hot across steps. Each position update
# depends on velocity changed by the preceding step. A watched update and
# an iteration-dependent update must still run in their original order.
cat >input.k <<'KORU'
import std/io
import std/store
std/store:new(rows, capacity: 32768) { x: i64, v: i64 }
std/store:new(seen, capacity: 32768) { x: i64 }
std/store:watch(seen)
! x value |> std/io:print.ln("seen {{ value:d }}")
std/store:insert(rows) { x: 0, v: 1 }
std/store:insert(rows) { x: 10, v: 3 }
std/store:insert(seen) { x: 0 }
std/store:insert(seen) { x: 10 }
for(0..4)
! each _ |> std/store:query(rows)
    ! query r |> std/store:stored { r.x: r.x + r.v, r.v: r.v + 1 }
for(0..2)
! each _ |> std/store:query(seen)
    ! query s |> std/store:stored { s.x: s.x + 1 }
for(0..3)
! each i |> std/store:query(rows)
    ! query t |> std/store:stored { t.x: t.x + @as(i64, @intCast(i)) }
std/store:query(rows)
! query p |> std/io:print.ln("{{ p.x:d }} {{ p.v:d }}")
KORU
koruc build --release=fast --compile-mem-mb=8192 input.k
[[ "$(./a.out)" == $'seen 1\nseen 11\nseen 2\nseen 12\n13 5\n31 7' ]]
[[ $(grep -c 'inline for (0..4) |__koru_sweep_step|' output_emitted.zig) == 1 ]]
