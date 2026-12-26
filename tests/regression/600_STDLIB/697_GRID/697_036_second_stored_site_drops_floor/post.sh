#!/bin/bash
# Pin: the decl memo inside grid.range must not outlive the items array it
# points into. Site 1's stored append rebuilds program.items; site 2's
# analyze resolves decls against the fresh array. Its write index is the
# return of `idv` — an immediate impl — so the proof runs
# callReturnRange → declFor → ctx.tors. A memoized *EventDecl from the
# previous items incarnation makes every ctx.tors.get miss and the write
# keeps its __koru_at floor (levenshtein_dp 19.5→38.6ms regression).
set -e

# 1. No checked access remains anywhere on g.
if grep -qE "__KoruGridT_g\.__koru_at\(" output_emitted.zig; then
    echo "FAIL: proven call-result index kept the floor at a later stored site"
    exit 1
fi

# 2. Sanity: trusted accesses are actually emitted — the check above is
#    not vacuous on a program that emits no grid accesses at all.
grep -qE "__KoruGridT_g\.__koru_wide\(" output_emitted.zig || {
    echo "FAIL: no trusted grid accesses emitted"
    exit 1
}
