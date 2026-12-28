#!/bin/bash
set -eu
# Signed keys 0,-3,-2,-1,0,1,2,3. Negative keys all select the default.
test "$(./output)" = "23 148"
# Only the small domain should specialize.
test "$(grep -c 'inline .*=> |__koru_small_key' output_emitted.zig)" = 1
