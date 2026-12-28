#!/bin/bash
set -eu
# The borrow and discharge name the same owner. Neither reads the other's result.
awk '
/spawnWg\(&__koru_par_wg_a,/ { spawn = NR }
/if \(__koru_par_sp_a\)/ { wait = NR; joins++ }
/const __koru_par_in_b:/ { copy = NR }
/spawnWg\(&__koru_par_wg_b,/ { finish = NR }
END {
    if (joins == 1 && spawn && spawn < wait && wait < copy && copy < finish) exit 0
    print "Expected the borrower to finish before copying the discharge input"
    exit 1
}
' output_emitted.zig
# Bits 1 and 2 bracket the borrow. Bit 4 records logical discharge, never a free.
actual=$(./output)
[[ "$actual" == "result 13" ]] || { echo "Expected result 13, got $actual"; exit 1; }
