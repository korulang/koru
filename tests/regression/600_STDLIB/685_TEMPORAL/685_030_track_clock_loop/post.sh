#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
fwd t=5 v=50
fwd t=10 v=0
fwd t=15 v=50
fwd t=25 v=50
fwd t=-3 v=70
fwd t=9.999 v=99.99
rev t=3 v=70
rev t=8 v=20
EXPECTED
