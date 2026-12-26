#!/bin/bash
# Pin: the sweep cursor is emitted TRUSTED — the widening + __koru_intcast
# spelling, never __koru_at — while an ordinary `cells[i]` under `for` in the
# same program keeps the floor.
set -e

# 1. No cursor ever goes through the floor.
if grep -q "__koru_at(__koru_gi" output_emitted.zig; then
    echo "FAIL: sweep cursor still routed through __koru_at"
    exit 1
fi

# 2. The trusted spelling (widen, then the vectorizer-safe cast) is emitted
#    for cursor reads.
grep -q "__koru_intcast(usize, main_module.__KoruGridT_cells.__koru_wide(__koru_gi" output_emitted.zig || {
    echo "FAIL: trusted cursor spelling (__koru_intcast + __koru_wide) not found on a cursor read"
    exit 1
}

# 3. A cursor-addressed write lands unchecked too — the write unit's own
#    parameter is trusted when the site's index is the cursor.
grep -q ")[[:space:]]*__koru_intcast(usize, main_module.__KoruGridT_cells.__koru_wide(__koru_gwx" output_emitted.zig \
 || grep -q "__koru_intcast(usize, main_module.__KoruGridT_cells.__koru_wide(__koru_gwx" output_emitted.zig || {
    echo "FAIL: cursor-addressed write unit still carries the floor"
    exit 1
}

# 4. The ordinary `for` index drops the floor too: `for(0..4)` binds i to
#    [0,3] and the grid is size 4, so the range pass proves it — the same
#    trusted spelling, reached through the interval channel instead of the
#    cursor's minted name.
grep -q "__koru_wide(i)" output_emitted.zig || {
    echo "FAIL: range-proven for index lost its trusted spelling"
    exit 1
}
