#!/bin/bash
set -eu
# Check the lock at its owner. A global count would miss a swapped exemption.
awk '
/>>> PROC:/ { proc = $4; seen[proc]++ }
/__koru_lockscope.m.lock\(\)/ { locks[proc]++ }
/defer __koru_lockscope.m.unlock\(\)/ { unlocks[proc]++ }
END {
    if (seen["shared"] == 1 && seen["guarded"] == 1 &&
        !locks["shared"] && !unlocks["shared"] &&
        locks["guarded"] == 1 && unlocks["guarded"] == 1) exit 0
    print "Expected only guarded to take and release the entry mutex"
    exit 1
}
' output_emitted.zig
actual=$(./output)
[[ "$actual" == 45 ]] || { echo "Expected 45, got $actual"; exit 1; }
