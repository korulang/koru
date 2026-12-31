#!/bin/bash
set -eu
# W(d) = 1 + 2W(d-1) + W(d-2), W(d <= 0) = 1. The weight distinguishes
# swapped edges and crosses the two-level expansion boundary twice.
test "$(./output)" = "358 15"
test "$(grep -Fc 'grow_event.__koru_tree_child(__koru_levels,' output_emitted.zig)" = 2
test "$(grep -Fc 'spine_event.handler(' output_emitted.zig)" = 2
