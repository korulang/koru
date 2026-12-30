#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
-- t0
activate 1 entry=0
-- t10
cross 1 local=10
-- t20
-- t25
heal 1
-- t30
activate 2 entry=30
cross 1 local=30
-- t40
cross 2 local=10
take 1
-- t41
activate 3 entry=41
-- t50
-- t51
cross 3 local=10
-- t80
burnout 2 local=50
-- t91
burnout 3 local=50
-- t95
cancel 2
-- t100
activate 2 entry=100
-- t150
burnout 2 local=50
row id=2 burning=1 active=1 entry=100 due=0 tick=150 damage=80
row id=3 burning=1 active=1 entry=41 due=0 tick=150 damage=75
EXPECTED
