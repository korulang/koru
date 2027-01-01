#!/bin/bash
# Three sites are read/read pairs: one checked load each, chosen by address.
set -eu
n=$(grep -c 'const __koru_rsp_[0-9]*: \[\*\]const' output_emitted.zig)
[ "$n" -eq 3 ] || { echo "FAIL: expected 3 address selects, found $n"; exit 1; }
