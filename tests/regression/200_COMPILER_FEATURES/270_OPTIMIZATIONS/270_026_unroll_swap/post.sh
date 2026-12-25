#!/bin/bash
set -eu

# Three swaps leave eight leaves with (x, y) = (7, 2). The third
# call goes through the residual handler after two inline expansions.
grep -q '__koru_unroll_' output_emitted.zig
actual=$(./output)
if [ "$actual" != 576 ]; then
    echo "expected 8 * 72 = 576 after swapping parameters, got $actual"
    exit 1
fi
