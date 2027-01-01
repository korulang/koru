#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
fwd t=1 v=20
fwd t=4 v=80
fwd t=6 v=100
fwd t=100 v=100
rev t=0 v=100
rev t=2 v=80
rev t=20 v=0
EXPECTED
