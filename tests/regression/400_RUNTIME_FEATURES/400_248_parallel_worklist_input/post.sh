#!/bin/bash
set -eu
# A serial fallback would give the same answer without exercising the worklist.
grep -qF 'paths_event.__wl.push(' output_emitted.zig
actual=$(./output)
[[ "$actual" == 12870 ]] || { echo "Expected 12870 paths, got $actual"; exit 1; }
