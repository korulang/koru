#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
pos=0 peak=8 lin=0 quad=0
pos=25 peak=8 lin=4 quad=2
pos=25 peak=4 lin=2 quad=1
pos=50 peak=8 lin=8 quad=8
pos=75 peak=8 lin=8 quad=8
pos=12.5 peak=8 lin=2 quad=0.5
return start=4 halfway=2 end=0
overshoot=10 elastic=-2
EXPECTED
