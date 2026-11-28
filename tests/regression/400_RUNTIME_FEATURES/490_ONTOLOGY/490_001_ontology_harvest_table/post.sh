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

# koruc ontology emit — the query surface: species-aware rows, transitions
# joined against the event declarations they claim (the 690_319 precedent:
# post.sh re-invokes koruc on the same input).
EMIT=$(koruc "$KORU_INPUT" ontology emit 2>&1)
echo "$EMIT"
echo "$EMIT" | grep -qF 'book-flight->error	verified	calls	verified' || { echo "FAIL: emit missed the verified transition"; exit 1; }
echo "$EMIT" | grep -qF 'booking-api	declared	external-system	entity' || { echo "FAIL: emit missed the entity species"; exit 1; }
echo "$EMIT" | grep -qF 'search-customers=>booking-api	declared	calls	relation' || { echo "FAIL: emit missed the relation row"; exit 1; }

# the filter selects rows touching a name — nothing fancier, by design
FILT=$(koruc "$KORU_INPUT" ontology emit booking 2>&1)
echo "$FILT" | grep -qF 'booking-api' || { echo "FAIL: filter lost booking-api"; exit 1; }
echo "$FILT" | grep -qF 'customer-history' && { echo "FAIL: filter leaked a non-matching row"; exit 1; }

echo "post: ontology table + emit verified"
