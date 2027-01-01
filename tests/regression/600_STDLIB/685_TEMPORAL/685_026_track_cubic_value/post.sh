#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0.25 v=19.451950950922946
t=0.5 v=50
t=0.75 v=80.54804904907706
EXPECTED
