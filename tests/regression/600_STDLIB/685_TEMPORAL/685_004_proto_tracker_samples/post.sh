#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0 peak=1 x=-100 opacity=0 visible=true
t=200 peak=1 x=10 opacity=0.5714285714285714 visible=true
t=200 peak=0.5 x=10 opacity=0.2857142857142857 visible=true
t=800 peak=1 x=0 opacity=1 visible=false
t=175 peak=1 x=-3.75 opacity=0.5 visible=true
t=275 peak=1 x=5 opacity=0.7857142857142857 visible=true
EXPECTED
