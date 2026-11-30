#!/bin/bash
# silence rows harvest into silence_table.txt in the compile cwd, keyed by
# canonical tor->branch and carrying the schema columns plus raw JSON.
set -e

[ -f silence_table.txt ] || { echo "FAIL: silence_table.txt missing"; exit 1; }
[ "$(wc -l < silence_table.txt | tr -d ' ')" = "1" ] || { echo "FAIL: row count drifted"; cat silence_table.txt; exit 1; }
grep -qF 'visitor-landing->sampler-ordered	at least 1 per 100 landing sessions	7	guessed	2026-11-30	derived from 0.045 conversion prior	' silence_table.txt || { echo "FAIL: canonical row missing"; cat silence_table.txt; exit 1; }
grep -qF '"next":"sampler-experience"' silence_table.txt || { echo "FAIL: extension field missing from raw"; cat silence_table.txt; exit 1; }
grep -qF '"alarm_after_days":7' silence_table.txt || { echo "FAIL: raw JSON missing"; cat silence_table.txt; exit 1; }
awk -F '\t' 'NF != 7 { exit 1 }' silence_table.txt || { echo "FAIL: row is not seven TSV columns"; cat silence_table.txt; exit 1; }

echo "post: silence table verified"
