#!/bin/sh
set -eu
test "$(./output)" = "10 10"
# Only the discarded straight-line call gets the release-fast hint.
test "$(grep -c 'always_inline.*sum_event.handler' output_emitted.zig)" = 1
grep -Fq 'const s = main_module.sum_event.handler(&.{' output_emitted.zig
grep -Fq '_ = main_module.loop_event.handler(&.{' output_emitted.zig
