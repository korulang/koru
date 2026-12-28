#!/bin/bash
set -eu
# A and C borrow left. B borrows right. Waiting for all three before D
# would preserve the result while losing the independence of the two owners.
awk '
/spawnWg\(&__koru_par_wg_[abc],/ { readers++; lastReader = NR }
/if \(__koru_par_sp_a\)/ { a = NR; na++ }
/if \(__koru_par_sp_b\)/ { b = NR; nb++ }
/if \(__koru_par_sp_c\)/ { c = NR; nc++ }
/const __koru_par_in_d:/ { left = NR }
/spawnWg\(&__koru_par_wg_d,/ { dispatch = NR }
/const __koru_par_in_e:/ { right = NR }
END {
    if (readers == 3 && na == 1 && nb == 1 && nc == 1 &&
        lastReader < a && lastReader < c && a < left && c < left && left < dispatch && dispatch < b && b < right) exit 0
    print "Expected each discharge to wait for exactly its own borrowers"
    exit 1
}
' output_emitted.zig
# Reader bits sum to 7. Left must see 1|2 and right must see 4.
actual=$(./output)
[[ "$actual" == "result 437" ]] || { echo "Expected result 437, got $actual"; exit 1; }
