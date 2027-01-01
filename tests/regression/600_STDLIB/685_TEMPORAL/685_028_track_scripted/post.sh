#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0 v=10
t=0.5 scripted from=10 to=20 factor=0.5 quad=12.5
t=1 v=20
t=1.5 v=30
EXPECTED
