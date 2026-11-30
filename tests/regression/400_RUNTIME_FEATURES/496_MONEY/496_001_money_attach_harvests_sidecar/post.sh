#!/bin/bash
# money rows harvest into money_table.txt in the compile cwd, keyed by
# canonical tor->branch and carrying the schema columns plus raw JSON.
set -e

[ -f money_table.txt ] || { echo "FAIL: money_table.txt missing"; exit 1; }
[ "$(wc -l < money_table.txt | tr -d ' ')" = "1" ] || { echo "FAIL: row count drifted"; cat money_table.txt; exit 1; }
grep -qF 'visitor-landing->sampler-ordered	earns	129	NOK	guessed	2026-11-30	129 kr sampler price invented for the drill sketch	' money_table.txt || { echo "FAIL: canonical row missing"; cat money_table.txt; exit 1; }
grep -qF '"next":"sampler-experience"' money_table.txt || { echo "FAIL: extension field missing from raw"; cat money_table.txt; exit 1; }
grep -qF '"currency":"NOK"' money_table.txt || { echo "FAIL: raw JSON missing"; cat money_table.txt; exit 1; }
awk -F '\t' 'NF != 8 { exit 1 }' money_table.txt || { echo "FAIL: row is not eight TSV columns"; cat money_table.txt; exit 1; }

echo "post: money table verified"
