#!/bin/bash
set -eu
test "$(grep -c 'inline fn __koru_guarded_rem' output_emitted.zig)" = 3
# A single reduction at equality would leave the first field at 7.
test "$(./output)" = "0 -2 1"
