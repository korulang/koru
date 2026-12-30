#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# same front end as 685_015, sheet input: declarations must regenerate
# byte-exact, and the trace must match the JSON-sourced pulse.
python3 ../685_015_named_asset_json_pulse/gen_pulse.py pulse-sheet.csv pulse-sheet.schema.json >"$work/regen.k"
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
