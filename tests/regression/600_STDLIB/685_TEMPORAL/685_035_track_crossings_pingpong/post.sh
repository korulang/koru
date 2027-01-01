#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
a win lo=3 li=true hi=7 hi=true
a done=1
b win lo=7 li=true hi=8 hi=true
b done=1
EXPECTED
