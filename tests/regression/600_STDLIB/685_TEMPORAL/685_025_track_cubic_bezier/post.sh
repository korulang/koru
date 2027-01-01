#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0.25 v=40.85105913553959
t=0.5 v=80.24033875848569
t=0.75 v=96.0458978348974
t=1.25 v=112.91619310473199
t=1.5 v=150
t=1.75 v=187.08380689526803
EXPECTED
