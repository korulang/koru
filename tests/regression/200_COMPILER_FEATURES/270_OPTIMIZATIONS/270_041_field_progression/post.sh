#!/bin/bash
set -eu
# 300 fresh fields with 39 overlapping even-step schedules per pass.
# Run with KORU_FIELD_PLAN=speed to exercise compact even-cycle masks.
test "$(./output)" = "9704100"
grep -Fq '.tryProgression(.' output_emitted.zig
grep -Fq 'tally.n += f.countMatches(' output_emitted.zig
