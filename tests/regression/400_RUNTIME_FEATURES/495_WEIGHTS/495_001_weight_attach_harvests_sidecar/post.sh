#!/bin/bash
# weights rows harvest into weights_table.txt in the compile cwd, keyed by
# canonical tor->branch and carrying the schema columns plus raw JSON.
set -e

[ -f weights_table.txt ] || { echo "FAIL: weights_table.txt missing"; exit 1; }
[ "$(wc -l < weights_table.txt | tr -d ' ')" = "1" ] || { echo "FAIL: row count drifted"; cat weights_table.txt; exit 1; }
grep -qF 'visitor-landing->sampler-ordered	0.045	guessed	2026-11-29	round-number cold-traffic sampler conversion prior; no venture evidence yet	' weights_table.txt || { echo "FAIL: canonical row missing"; cat weights_table.txt; exit 1; }
grep -qF '"next":"sampler-experience"' weights_table.txt || { echo "FAIL: extension field missing from raw"; cat weights_table.txt; exit 1; }
grep -qF '"provenance":"guessed"' weights_table.txt || { echo "FAIL: raw JSON missing"; cat weights_table.txt; exit 1; }
awk -F '\t' 'NF != 6 { exit 1 }' weights_table.txt || { echo "FAIL: row is not six TSV columns"; cat weights_table.txt; exit 1; }

echo "post: weights table verified"
