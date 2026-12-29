#!/bin/bash
set -eu
# Leaves 32..63 cross the inline depth and re-enter the ordinary handler.
test "$(./output)" = 1520
test "$(grep -c 'inline fn __koru_tree_step' output_emitted.zig)" = 2
test "$(grep -c '__koru_tree_child(__koru_levels,' output_emitted.zig)" = 4

# Fuse a preorder fill and a fold. Observe every row after the last
# iteration. Negative odd remainders can give internal nodes tag zero.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat >tree.k <<'KORU'
import std/io
import std/grid

std/grid:new(nodes, size: 63) { kind: 0[i32], a: 0[i32], b: 0[i32] }

pub tor r1 { x: i64 } -> i64

r1 -> @rem(x * 7, 101)

pub tor hash-at { s: i64, i: i64 } -> i64

hash-at = r1(x: s + i): h1 |> r1(x: h1): h2 -> h2

pub tor grow { s: i64, idx: i64, depth: i64, h: i64 } -> i64

grow = if(depth == 0)
| then |> hash-at(s, i: idx): v
    |> [with]std/grid:stored { nodes[@as(usize, @intCast(h))].kind: 0,
          nodes[@as(usize, @intCast(h))].a: @as(i32, @intCast(@rem(v, 13))),
          nodes[@as(usize, @intCast(h))].b: 0 }: _ -> h
| else |> hash-at(s, i: idx): v
    |> stored { nodes[@as(usize, @intCast(h))].kind: @as(i32, @intCast(1 + @rem(v, 2))),
          nodes[@as(usize, @intCast(h))].a: @as(i32, @intCast(h + 1)),
          nodes[@as(usize, @intCast(h))].b: @as(i32, @intCast(h + (@as(i64, 1) << @as(u6, @intCast(depth))))) }: _
    |> grow(s, idx: idx * 2 + 1, depth: depth - 1, h: h + 1): _
    |> grow(s, idx: idx * 2 + 2, depth: depth - 1, h: h + (@as(i64, 1) << @as(u6, @intCast(depth)))): _ -> h

pub tor reduce { h: i64 } -> i64

reduce = if(nodes[@as(usize, @intCast(h))].kind == 0)
| then -> @as(i64, nodes[@as(usize, @intCast(h))].a)
| else |> reduce(h: @as(i64, nodes[@as(usize, @intCast(h))].a)): l
    |> reduce(h: @as(i64, nodes[@as(usize, @intCast(h))].b)): r
    |> if(nodes[@as(usize, @intCast(h))].kind == 1)
        | then -> @rem(l + r, 1009)
        | else -> @rem(l * r, 1009)

capture { seed: 3[i64], sum: 0[i64] }
! as state |> for(0..3)
    ! each t |> grow(s: state.seed + @as(i64, @intCast(t)) * 7, idx: 1, depth: 5, h: 0): _ |> reduce(h: 0): result |> captured { sum: state.sum + result }
| captured out |> std/io:print.ln("{{ out.sum:d }}")

for(0..63)
    ! each j |> std/io:print.ln("{{ nodes[@as(usize, @intCast(j))].kind:d }} {{ nodes[@as(usize, @intCast(j))].a:d }} {{ nodes[@as(usize, @intCast(j))].b:d }}")
KORU
for mode in positive negative large renamed link child root column; do
    case "$mode" in
        positive) cp tree.k input.k ;;
        negative) sed 's/seed: 3\[/seed: -97[/' tree.k >input.k ;;
        large) sed 's/seed: 3\[/seed: 188232082384791340[/' tree.k >input.k ;;
        renamed) perl -pe 's/\bidx\b/index/g; s/\bh\b/row/g; s/\bdepth\b/level/g; s/\bv\b/hash/g; s/\bl\b/left/g; s/\br\b/right/g; s/\bs\b/start/g' tree.k >input.k ;;
        column) sed 's/\.b)): r/.a)): r/' tree.k >input.k ;;
        link) sed 's/\.b: @as(i32, .*/.b: @as(i32, @intCast(h + 1)) }: _/' tree.k >input.k ;;
        child) sed 's/idx \* 2 + 2/idx * 2 + 1/' tree.k >input.k ;;
        root) sed 's/reduce(h: 0)/reduce(h: 1)/' tree.k >input.k ;;
    esac
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    ./output >actual
    case "$mode" in
        positive|negative|large|renamed) grep -q '__koru_tree_fold' output_emitted.zig ;;
        *) if grep -q '__koru_tree_fold' output_emitted.zig; then exit 1; fi ;;
    esac
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done
