#!/bin/bash
set -eu
# Executing C later cannot repair a premature by-value input copy.
actual=$(./output)
[[ "$actual" == 27 ]] || { echo "Expected 27, got $actual"; exit 1; }
# Check dominance even when the producer happens to finish before the copy.
# A barrier on all siblings would also give 27 but unnecessarily wait for B.
awk '
/spawnWg\(&__koru_par_wg_a,/ { spawn_a = NR }
/spawnWg\(&__koru_par_wg_b,/ { spawn_b = NR }
/if \(__koru_par_sp_a\)/ { wait_a = NR; joins_a++ }
/const __koru_par_in_c:/ { input_c = NR }
/spawnWg\(&__koru_par_wg_c,/ { spawn_c = NR }
/if \(__koru_par_sp_b\)/ { wait_b = NR; joins_b++ }
/if \(__koru_par_sp_c\)/ { wait_c = NR; joins_c++ }
/return c \+ b;/ { result = NR }
END {
    if (joins_a == 1 && joins_b == 1 && joins_c == 1 &&
        spawn_a && spawn_a < spawn_b && spawn_b < wait_a && wait_a < input_c &&
        input_c < spawn_c && spawn_c < wait_b && spawn_c < wait_c &&
        wait_b < result && wait_c < result) exit 0
    print "Expected A joined before C input and B and C joined only at the sum"
    exit 1
}
' output_emitted.zig
