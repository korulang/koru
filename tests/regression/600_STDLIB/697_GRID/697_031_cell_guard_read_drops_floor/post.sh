#!/bin/bash
# Pin: the Lane K cell-range + guard-refinement proof. `st.dn` is written
# only as literal 8 (cell [8,8]); `st.pos` is the saturating cursor
# `st.pos + @intFromBool(st.pos < st.dn)`. Inside step's
# `if(st.pos < st.dn)` then-arm the guard refines pos <= 7, so rd's
# `g[st.pos]` read (size 16) proves against the cell table and must emit
# `__koru_wide` — never `__koru_at`. The literal `g[3]` write proves too.
set -e

# 1. The cell-derived, guard-refined read dropped the floor.
grep -qE "__KoruGridT_g\.__koru_wide\(@as\(usize, @intCast\(__koru_store_st\.pos\)\)\)" output_emitted.zig || {
    echo "FAIL: cell+guard-proven index kept the floor"
    exit 1
}

# 2. No checked grid access remains anywhere in the program.
if grep -qE "__KoruGridT_g\.__koru_at\(" output_emitted.zig; then
    echo "FAIL: a proven index still routes through __koru_at"
    exit 1
fi

# 3. The literal write still proves — the floor is refused selectively.
grep -qE "__koru_wide\(3\)" output_emitted.zig || {
    echo "FAIL: literal index lost its proof"
    exit 1
}
