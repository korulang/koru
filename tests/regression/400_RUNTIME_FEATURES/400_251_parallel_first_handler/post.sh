#!/bin/bash
set -eu
# The event at the head of the parallel group must be protected too.
awk '
/>>> PROC:/ { owner = $4 }
/__koru_lockscope\.m\.lock\(\)/ { locks[owner]++ }
/defer __koru_lockscope\.m\.unlock\(\)/ { unlocks[owner]++ }
/spawnWg\(&__koru_par_wg_/ { workers++ }
END {
    if (workers == 2 && locks["guarded"] == 1 && unlocks["guarded"] == 1 &&
        locks["shared"] == 1 && unlocks["shared"] == 1) exit 0
    print "Expected both parallel handlers to take and release their entry mutex"
    exit 1
}
' output_emitted.zig
actual=$(./output)
[[ "$actual" == 22 ]] || { echo "Expected 22, got $actual"; exit 1; }
