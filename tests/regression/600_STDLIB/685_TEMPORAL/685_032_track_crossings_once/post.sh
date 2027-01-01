#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
a win lo=0 li=true hi=3 hi=true
a done=1
b win lo=3 li=false hi=5 hi=true
b done=1
c win lo=5 li=false hi=10 hi=true
c done=1
d done=0
EXPECTED
