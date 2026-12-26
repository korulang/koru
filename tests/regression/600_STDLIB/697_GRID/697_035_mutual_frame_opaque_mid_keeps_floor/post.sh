#!/bin/bash
# Pin: the negative direction — an index the range pass cannot prove
# KEEPS its `__koru_at` floor. `w` is fed `g[0].v - g[0].v`: grid reads
# are opaque to the analysis, so w joins `top`, mid = divTrunc(...,2)
# stays `top`, and the g[mid] read inside lb must stay checked even
# though the runtime value (0) keeps every access in range. The literal
# g[0] reads DO prove and must drop the floor — the pin checks both
# spellings in one file.
set -e

# 1. The unproven mid index keeps the floor.
grep -qE "__KoruGridT_g\.__koru_at\(@as\(usize, @intCast\(mid\)\)\)" output_emitted.zig || {
    echo "FAIL: unproven mutual-frame mid index lost the floor"
    exit 1
}

# 2. The literal g[0] reads still prove — the floor is refused
#    selectively, not blanket-kept.
grep -qE "__koru_wide\(@as\(usize, @intCast\(0\)\)\)" output_emitted.zig || {
    echo "FAIL: literal index lost its proof"
    exit 1
}
