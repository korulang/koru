#!/bin/bash
set -eu
grep -q '__koru_compose_rem' output_emitted.zig

# A separate use of the first result must keep the two-step computation.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
sed 's/step(x: a): b -> b/step(x: a): b -> b + a/' "$root/${KORU_INPUT:-input.k}" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_compose_rem' output_emitted.zig; then exit 1; fi
test "$(./output)" = "33 -33 15"
