#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=5 v=50
t=12 v=80
t=15 v=50
t=22 v=20
t=25 v=50
t=35 v=50
EXPECTED
