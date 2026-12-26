#!/bin/bash
# Pin: the negative direction — the SAME cursor shape, but `st.dn` is fed
# by `src[0].v`, a grid read that is opaque to the analysis. The cell
# joins `top`, the `st.pos < st.dn` guard refines nothing, and rd's
# `g[st.pos]` read must KEEP its `__koru_at` floor even though the
# runtime values (dn=8, pos 0..7) are comfortably in range. The literal
# `src[0]`/`g[3]` accesses DO prove and must drop the floor.
set -e

# 1. The unproven cell-derived index keeps the floor in rd's body.
grep -qE "__KoruGridT_g\.__koru_at\(@as\(usize, @intCast\(__koru_store_st\.pos\)\)\)" output_emitted.zig || {
    echo "FAIL: unproven cell index lost the floor"
    exit 1
}

# 2. Literal indices still prove — the floor is refused selectively.
grep -qE "__koru_wide\(3\)" output_emitted.zig || {
    echo "FAIL: literal g[3] write lost its proof"
    exit 1
}
grep -qE "__KoruGridT_src\.__koru_wide\(@as\(usize, @intCast\(0\)\)\)" output_emitted.zig || {
    echo "FAIL: literal src[0] read lost its proof"
    exit 1
}
