#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# print/reimport stability: the checked-in declarations must be exactly
# what the front end emits from the asset — no hand edits, no drift.
python3 gen_pulse.py pulse.json >"$work/regen.k"
diff -u input.k "$work/regen.k"
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
t=25 peak=8 w=4
t=25 peak=4 w=2
t=100 peak=8 w=0
t=50 peak=8 w=8
peak
complete
-- advance 0->110 done
peak
complete
-- advance 0->50->50->110 done
EXPECTED
