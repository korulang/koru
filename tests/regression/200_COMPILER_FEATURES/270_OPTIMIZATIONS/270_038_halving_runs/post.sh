#!/bin/bash
set -eu
test "$(./output)" = "0 8 111 62"
grep -q '__koru_halvings' output_emitted.zig

root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# A different odd step, negative input reaching +2, and a large
# safe odd input for n+3. The latter reaches 2^62 after one step.
sed '/^countSteps(n: 1):/,$d;s/3 \* n + 1/1 * n + 3/' "$root/input.k" >input.k
cat >>input.k <<'KORU'
countSteps(n: -1): a
|> countSteps(n: 5): b
|> countSteps(n: 4611686018427387901): c
|> std/io:print.ln("{{ a:d }} {{ b:d }} {{ c:d }}")
KORU
build() {
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
}
build
test "$(./output)" = "2 4 63"
grep -q '__koru_halvings' output_emitted.zig

# A different stop can occur inside a run. A different return can
# observe the skipped states. Each variant must keep the original calls.
refuse() {
    sed '/^countSteps(n: 1):/,$d' "$root/input.k" | sed "$1" >input.k
    echo 'countSteps(n: 4): r |> std/io:print.ln("{{ r:d }}")' >>input.k
    build
    if grep -q '__koru_halvings' output_emitted.zig; then exit 1; fi
    test "$(./output)" = "$2"
}
refuse 's/n == 1/n == 2/' 1
refuse 's/@divTrunc(n, 2)/@divTrunc(n, 4)/' 1
refuse 's/1 + v/n + v/' 6
refuse 's/1 + v/2 + v/' 4
