#!/bin/bash
set -eu
# W(d) = 1 + 2W(d-1) + W(d-2), W(d <= 0) = 1. The weight distinguishes
# swapped edges and crosses the two-level expansion boundary twice.
test "$(./output)" = "358 15 1093 121 364"
test "$(grep -Fc 'grow_event.__koru_tree_child(__koru_levels,' output_emitted.zig)" = 2
test "$(grep -Fc 'spine_event.handler(' output_emitted.zig)" = 2
# Peel a lone root only. Leave two-level starts and full groups alone.
grep -Fq 'paired_event.__koru_tree_step(0,' output_emitted.zig
grep -Fq 'const tree4 = main_module.paired_event.handler(' output_emitted.zig
grep -Fq 'paired_event.handler(&.{ .level = 5 }' output_emitted.zig
grep -Fq 'grow_event.handler(&.{ .level = 6 }' output_emitted.zig
test "$(grep -Fc 'paired_event.__koru_tree_step(' output_emitted.zig)" = 1
test "$(grep -Fc 'grow_event.__koru_tree_step(' output_emitted.zig)" = 0
# Both binary constructors acquire a cache at entry. Each mint uses
# that slot. The one-child spine keeps the public handler.
test "$(grep -Fc 'return __koru_recur(__koru_cache.current(), __koru_event_input);' output_emitted.zig)" = 2
test "$(grep -Fc 'mint_Sapling_event.__koru_mint(__koru_slot,' output_emitted.zig)" = 4
grep -Fq 'const __koru_a = __koru_cache.Creator{ .slot = __koru_slot };' output_emitted.zig
