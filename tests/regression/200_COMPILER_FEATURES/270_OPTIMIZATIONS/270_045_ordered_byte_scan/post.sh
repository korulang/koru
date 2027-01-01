#!/bin/bash
set -eu
test "$(./output)" = '19 1021618'
grep -q '__koru_scan_mask' output_emitted.zig

# The false branch is observable here. Skipping it would miss row 3.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
sed 's/| else -> row/| else |> activate(row): r -> r/;s/stop: 19/stop: 4/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_scan_mask' output_emitted.zig; then exit 1; fi
test "$(./output)" = '4 10203'
