#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
a win lo=19 li=false hi=22 hi=true
a win lo=0 li=true hi=2 hi=true
a done=2
b done=0
t=19 v=150
t=22 v=50
t=30 v=100
EXPECTED
