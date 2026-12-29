#!/bin/bash
set -eu
# Default, guarded reverse, three passes at one site, a fresh site, forward.
test "$(./output)" = "123""31""123321123""123""123"
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
for bad in order 'order(sideways)' 'order(reverse,forward)' 'order(reverse)|order(forward)'; do
    sed "s/\[order(reverse)\]/[$bad]/" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    if "$root/backend" output >log 2>&1; then
        echo "unexpectedly accepted [$bad]"
        exit 1
    fi
    grep -Fq 'std/grid:sweep' log
    grep -Fq 'alternating' log
done
