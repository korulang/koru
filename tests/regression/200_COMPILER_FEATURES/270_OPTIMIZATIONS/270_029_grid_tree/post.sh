#!/bin/bash
set -eu
# Leaves 32..63 cross the inline depth and re-enter the ordinary handler.
test "$(./output)" = 1520
test "$(grep -c 'inline fn __koru_tree_step' output_emitted.zig)" = 2
test "$(grep -c '__koru_tree_child(__koru_levels,' output_emitted.zig)" = 4
