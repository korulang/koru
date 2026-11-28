#!/bin/bash
# ontology rows harvest into ontology_table.txt in the compile cwd at
# transform time — keyed by canonical target, kind column, one-line body.
set -e

[ -f ontology_table.txt ] || { echo "FAIL: ontology_table.txt missing"; exit 1; }

grep -qF 'booking-api	external-system	' ontology_table.txt || { echo "FAIL: entity row missing"; exit 1; }
grep -qF 'search-customers=>booking-api	calls	' ontology_table.txt || { echo "FAIL: edge row missing"; exit 1; }
grep -qF 'Tokens expire after 20 minutes' ontology_table.txt || { echo "FAIL: row body missing"; exit 1; }
grep -q 'search-customers	use-case	' ontology_table.txt || { echo "FAIL: use-case row missing"; exit 1; }
grep -qF 'book-flight->error	calls	' ontology_table.txt || { echo "FAIL: transition row missing"; exit 1; }

# one row per target — upsert idempotence across the compile
[ "$(wc -l < ontology_table.txt | tr -d ' ')" = "4" ] || { echo "FAIL: row count drifted"; cat ontology_table.txt; exit 1; }

echo "post: ontology table verified"
