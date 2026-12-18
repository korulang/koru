#!/bin/bash
# string fields are escaped inside the TSV sidecar, unknown fields survive in
# raw, and a repeated key upserts rather than appending a stale row.
set -e

[ -f weights_table.txt ] || { echo "FAIL: weights_table.txt missing"; exit 1; }
[ "$(wc -l < weights_table.txt | tr -d ' ')" = "1" ] || { echo "FAIL: upsert appended"; cat weights_table.txt; exit 1; }
! grep -qF 'stale row' weights_table.txt || { echo "FAIL: stale row survived"; cat weights_table.txt; exit 1; }
grep -qF 'line one\nline two\tindented' weights_table.txt || { echo "FAIL: escaped source missing"; cat weights_table.txt; exit 1; }
awk -F '\t' 'NF != 6 { exit 1 }' weights_table.txt || { echo "FAIL: escaping leaked a TSV boundary"; cat weights_table.txt; exit 1; }
grep -qF '"next":"sampler-experience"' weights_table.txt || { echo "FAIL: raw extension missing"; cat weights_table.txt; exit 1; }

echo "post: weights escaping and upsert verified"
