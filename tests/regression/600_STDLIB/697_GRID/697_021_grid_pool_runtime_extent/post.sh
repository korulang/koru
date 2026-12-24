#!/bin/sh
# The pool rides the grid lowering path with one storage-kind flag: slice
# columns index as `(grid.f)[i]` — no `&` base pin (`*[]T` can't index) —
# while the fixed `cells` array keeps `(&grid.f)[i]`.
EMIT=$(ls output_emitted.zig 2>/dev/null || ls emitted.zig 2>/dev/null)
grep -q "(__koru_grid_ops.j)\[" "$EMIT" || grep -q "__koru_grid_ops.j)\[" "$EMIT" || { echo "pool slice index missing"; exit 1; }
grep -q "(&main_module.__koru_grid_cells.v)\[" "$EMIT" || grep -q "(&__koru_grid_cells.v)\[" "$EMIT" || { echo "array pin shape missing"; exit 1; }

# Exercise the emitted handlers at runtime, including a mixed allocation.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$EMIT" "$tmp/pool.zig"
alloc=$(sed -n 's/.*pub const __grid_poolalloc_ops_\(L[0-9]*\)_event =.*/\1/p' "$EMIT")
free=$(sed -n 's/.*pub const __grid_poolfree_ops_\(L[0-9]*\)_event =.*/\1/p' "$EMIT")
cat >>"$tmp/pool.zig" <<EOF_ZIG

test "pool chooses storage per column and reinitializes on reuse" {
    const s = @import("std");
    const Pool = main_module.__KoruGridT_ops;
    const grid = &main_module.__koru_grid_ops;
    const page = s.heap.pageSize();
    try s.testing.expect(Pool.__koru_small(u8, page));
    try s.testing.expect(!Pool.__koru_small(u8, page + 1));
    try s.testing.expect(!Pool.__koru_small(i64, page));
    for ([_]usize{ 0, 8, 8, page, page + 1, 8 }) |n| {
        _ = main_module.__grid_poolalloc_ops_${alloc}_event.handler(&.{ .__koru_pooln_ops_${alloc} = @intCast(n) });
        try s.testing.expect(Pool.__koru_size == n);
        for (grid.o, grid.j, grid.tag) |*o, *j, *tag| {
            try s.testing.expect(o.* == 0 and j.* == 0 and tag.* == 7);
            o.* = 42;
            j.* = 42;
            tag.* = 42;
        }
        _ = main_module.__grid_poolfree_ops_${free}_event.handler(&.{});
        try s.testing.expect(Pool.__koru_size == 0 and grid.o.len == 0 and grid.j.len == 0 and grid.tag.len == 0);
    }
}
EOF_ZIG
zig test -lc "$tmp/pool.zig"
