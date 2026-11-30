#!/bin/bash
# Demand is emitted-shape evidence: exactly the first parse site may carry a
# node result; the text-only and discarded-value sites must stay flat spans.
set -u
if [ ! -f output_emitted.zig ]; then
  echo "FAIL: output_emitted.zig missing"
  exit 1
fi
tree_results=$(grep -Fo 'node: *const __N_' output_emitted.zig | wc -l | tr -d ' ')
span_results=$(grep -Fo 'end: usize, text: []const u8' output_emitted.zig | wc -l | tr -d ' ')
if [ "$tree_results" != "1" ] || [ "$span_results" != "2" ]; then
  echo "FAIL: parser demand shapes tree=$tree_results span=$span_results (want tree=1 span=2)"
  exit 1
fi
echo "PASS: parser demand shapes tree=1 span=2"
