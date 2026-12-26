#!/bin/bash
# Pin: a counted-for induction variable proven in range flows through a
# tor CALL into the callee's parameter — the range pass's interprocedural
# half. `for(0..8) ! each i` binds [0,7]; the stored write proves against
# size 8 at the site, and `rd`'s `i` param joins the same [0,7] at the
# `rd(i: ...)` call, so `g[i]` inside rd's flow body proves too. Every
# grid access must emit `__koru_wide`; `__koru_at` may appear only as
# the helper definition.
set -e

# 1. The stored write's index dropped the floor.
grep -qE "__koru_gwx0 = main_module\.__KoruGridT_g\.__koru_wide" output_emitted.zig || {
    echo "FAIL: proven loop index kept the floor on the stored write"
    exit 1
}

# 2. rd's flow-body read dropped the floor — the interprocedural proof.
grep -qE "__koru_wide\(@as\(usize, @intCast\(i\)\)\)" output_emitted.zig || {
    echo "FAIL: callee param read kept the floor — call-site range did not reach the decl body"
    exit 1
}

# 3. No checked access remains anywhere in the program.
if grep -qE "__KoruGridT_g\.__koru_at\(" output_emitted.zig; then
    echo "FAIL: a proven index still routes through __koru_at"
    exit 1
fi
