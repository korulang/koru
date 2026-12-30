#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
-- t0
-- t10
ward-spent
cross 1
-- t20
-- t25
heal 1
-- t30
ward-spent
cross 1
-- t40
ward-spent
hold 2
-- t50
ward spent=3 budget=2
EXPECTED
