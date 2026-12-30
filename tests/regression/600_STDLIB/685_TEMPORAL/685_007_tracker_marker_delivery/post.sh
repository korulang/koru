#!/usr/bin/env bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./output >"$work/actual" 2>&1
diff -u - "$work/actual" <<'EXPECTED'
begin
-- enter done
settled at=350
announce at=350 visible=true
hide at=800 visible=false
-- one-shot done
begin
settled at=350
announce at=350 visible=true
hide at=800 visible=false
-- split done
-- empty spans done
sample-only visible@275=true
EXPECTED
