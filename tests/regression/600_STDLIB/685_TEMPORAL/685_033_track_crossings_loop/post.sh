#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
a win lo=2 li=false hi=8 hi=true
a done=1
b win lo=8 li=false hi=12 hi=true
b win lo=0 li=true hi=2 hi=true
b done=2
c win lo=2 li=false hi=4 hi=true
c done=1
EXPECTED
