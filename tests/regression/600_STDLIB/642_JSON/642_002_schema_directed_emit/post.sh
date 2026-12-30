#!/bin/sh
# Keep both speedups in the generated schema helpers. The quote mask
# must decide the hit without a second input load, and dynamic integer
# fields must have a decimal path independent of generic formatting.
set -eu
grep -E '^ *fn __jstr_' output_emitted.zig | grep -q '@ctz(quotes)' || {
    echo "JSON scanner lost direct quote detection"; exit 1
}
grep -E '^ *fn __jwnum_' output_emitted.zig | grep -q 'digits2(' || {
    echo "JSON integer writer lost decimal pairs"; exit 1
}
