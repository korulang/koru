#!/bin/bash
# Pin: the negative direction — an index the range pass cannot prove
# KEEPS its `__koru_at` floor. `rd`'s `x` param is fed `g[3].v - 40`: a
# grid read is opaque to the analysis, so `x` joins `top` and both the
# decl-body read and the call-site inlined read must stay checked even
# though the runtime value (2) is in range. The literal `g[2]`/`g[3]`
# writes and the inner `g[3]` read DO prove and must drop the floor.
set -e

# 1. The unproven param index keeps the floor — decl body.
grep -qE "__KoruGridT_g\.__koru_at\(@as\(usize, @intCast\(x\)\)\)" output_emitted.zig || {
    echo "FAIL: unproven index lost the floor in the callee body"
    exit 1
}

# 2. The call-site inlined read keeps the floor too.
grep -qE "__KoruGridT_g\.__koru_at\(@as\(usize, @intCast\(\(" output_emitted.zig || {
    echo "FAIL: unproven index lost the floor at the inlined call site"
    exit 1
}

# 3. Literal indices still prove — the floor is refused selectively, not
#    blanket-kept.
grep -qE "__koru_wide\(3\)" output_emitted.zig || {
    echo "FAIL: literal index lost its proof"
    exit 1
}
grep -qE "__koru_gwx0 = main_module\.__KoruGridT_g\.__koru_wide\(2\)" output_emitted.zig || {
    echo "FAIL: literal stored write lost its proof"
    exit 1
}

# A check on a clamped index cannot justify a read at the original index.
grep -Fq '__KoruGridT_g.__koru_at(y)' output_emitted.zig || {
    echo "FAIL: clamped write incorrectly proved the original index"
    exit 1
}
