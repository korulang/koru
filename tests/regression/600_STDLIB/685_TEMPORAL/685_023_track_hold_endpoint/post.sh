#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0 v=0
t=0.5 v=0
t=0.999 v=0
t=1 v=10
t=1.5 v=15
t=2 v=20
t=3 v=20
EXPECTED
