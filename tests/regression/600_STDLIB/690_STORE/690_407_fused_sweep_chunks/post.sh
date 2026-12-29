#!/bin/bash
set -eu
# Automatic fusion is enabled only for the release=fast backend.
release_output="$PWD/output_release_emitted.zig"
rm -f "$release_output"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp input.k "$work/"
cd "$work"
koruc build --release=fast --compile-mem-mb=8192 input.k
# The observed store stays ordered. Only the two adjacent row updates fuse.
[[ $(grep -c 'const __koru_sweep_chunk =' output_emitted.zig) == 1 ]]
[[ $(grep -c 'fused into preceding sweep' output_emitted.zig) == 1 ]]
grep -q 'const __width = @min(32,' output_emitted.zig
# 524289 rows leave an uneven partition. Sum 2*(i+1) over the entire store.
[[ "$(./a.out)" == $'seen 5\nseen 9\nseen 6\nseen 10\n274879479810' ]]
cp output_emitted.zig "$release_output"
