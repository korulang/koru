#!/bin/bash
set -eu
test "$(grep -c 'inline fn __koru_inline_rem' output_emitted.zig)" = 3
test "$(./output)" = "27 -37 32 33"
