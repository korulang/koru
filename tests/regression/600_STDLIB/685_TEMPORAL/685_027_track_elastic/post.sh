#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=0.25 v=-0.5524271728019903
t=0.5 v=-1.5624999999999993
t=0.75 v=8.83883476483184
t=1.25 v=191.16116523516814
t=1.5 v=201.5625
t=1.75 v=200.552427172802
t=2.25 v=199.21875
t=2.5 v=250
t=2.75 v=300.78125
t=3.25 v=395.58058261758407
t=3.5 v=400.78125
t=3.75 v=400.276213586401
EXPECTED
