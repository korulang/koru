#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
a win lo=12 li=true hi=14 hi=false
a done=1
b win lo=6 li=true hi=12 hi=false
b done=1
c win lo=5 li=false hi=6 hi=false
c win lo=14 li=true hi=15 hi=false
c done=2
d win lo=13 li=true hi=15 hi=true
d done=1
EXPECTED
