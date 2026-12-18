#!/bin/bash
# skills emit — list and dump retrieval over the program's skill blocks.
set -e

LIST=$(koruc "$KORU_INPUT" skills 2>&1)
echo "$LIST"
echo "$LIST" | grep -q '^booking$' || { echo "FAIL: skills list missed booking"; exit 1; }

DUMP=$(koruc "$KORU_INPUT" skills booking 2>&1)
echo "$DUMP"
echo "$DUMP" | grep -q 'Book flights through the upstream API' || { echo "FAIL: dump lost the prose"; exit 1; }

MISS=$(koruc "$KORU_INPUT" skills nonexistent 2>&1)
echo "$MISS" | grep -q "no skill named" || { echo "FAIL: missing skill not taught"; exit 1; }

echo "post: skills emit verified"
