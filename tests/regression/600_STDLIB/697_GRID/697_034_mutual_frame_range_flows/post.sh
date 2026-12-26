#!/bin/bash
# Pin: mutual-frame range flow — lb/iflb1's param accs carry [0,16]
# bounds through the recursion fixpoint and @divTrunc keeps mid
# provable, so the g[mid] read emits __koru_wide at BOTH emission
# sites (the mutual-frame fusion duplicates the .lb arm into each
# handler impl). No __koru_at call may remain on grid g.
set -e

# 1. The mid index dropped the floor — decl-body spelling.
grep -qE "__koru_wide\(@as\(usize, @intCast\(mid\)\)\)" output_emitted.zig || {
    echo "FAIL: mutual-frame mid index kept the floor"
    exit 1
}

# 2. No checked access remains anywhere on grid g.
if grep -qE "__KoruGridT_g\.__koru_at\(" output_emitted.zig; then
    echo "FAIL: a proven mutual-frame index still routes through __koru_at"
    exit 1
fi
