#!/bin/bash
# The kernel explainer reports the chooser's DECISION per std/kernel:init
# site — chosen vs form, the decisive guard as reason — plus the frontend
# literal-bound warning, not just form-legality. Three sites pin it:
# small literal -> aos-serial, store -> store-soa, and an 8192x9
# all-plain-self literal -> soa-columns with the bound warning fired.
set -e

INPUT="${KORU_INPUT:-input.k}"
echo "=== koruc $INPUT explain ==="
OUT=$(koruc "$INPUT" explain 2>&1)
echo "$OUT"

# Extract one init site's section: from its `  kernel:init(<name>)` heading
# to the next heading — every entry line is indented 4 spaces, section
# headings 2 (or 📖 at column 0). (BSD awk: no \S — match on the indent.)
ksec() {
    awk -v name="$1" '
        !f && index($0, "kernel:init(" name ") — ") { f=1; print; next }
        f && $0 !~ /^    / && $0 !~ /^$/ { exit }
        f { print }
    ' <<< "$OUT"
}

SMALL=$(ksec Small)
STORE=$(ksec world)
BIG=$(ksec Big)

[ -n "$SMALL" ] || { echo "FAIL: Small init section missing"; exit 1; }
[ -n "$STORE" ] || { echo "FAIL: store init section missing"; exit 1; }
[ -n "$BIG" ] || { echo "FAIL: Big init section missing"; exit 1; }

# Small literal: form is literal, chosen stays AoS serial below threshold.
echo "$SMALL" | grep -q "form = literal \[_\]T array" || { echo "FAIL: small literal form missing"; exit 1; }
echo "$SMALL" | grep -q "chosen = aos-serial" || { echo "FAIL: small literal chosen missing"; exit 1; }
echo "$SMALL" | grep -q "layout = aos" || { echo "FAIL: small literal layout missing"; exit 1; }
echo "$SMALL" | grep -q "literal dataset 2 rows below the SoA threshold 8192" || { echo "FAIL: small literal reason missing"; exit 1; }
if echo "$SMALL" | grep -q "frontend literal wall"; then
    echo "FAIL: bound warning fired on a 2-row literal"; exit 1
fi

# Store init: form forces SoA; chosen reports store-soa.
echo "$STORE" | grep -q "form = store:new columns" || { echo "FAIL: store form missing"; exit 1; }
echo "$STORE" | grep -q "chosen = store-soa" || { echo "FAIL: store chosen missing"; exit 1; }
echo "$STORE" | grep -q "layout = soa" || { echo "FAIL: store layout missing"; exit 1; }
echo "$STORE" | grep -q "store-backed init is already SoA" || { echo "FAIL: store reason missing"; exit 1; }

# Big literal: chooser picks synthesized SoA columns; bound warning fires.
echo "$BIG" | grep -q "kernel:init(Big) — literal dataset (SoA-columns)" || { echo "FAIL: SoA-columns heading missing"; exit 1; }
echo "$BIG" | grep -q "chosen = soa-columns" || { echo "FAIL: soa-columns chosen missing"; exit 1; }
echo "$BIG" | grep -q "layout = soa" || { echo "FAIL: soa-columns layout missing"; exit 1; }
echo "$BIG" | grep -q "literal dataset 8192 rows >= 8192, all 1 ops plain self" || { echo "FAIL: soa-columns reason missing"; exit 1; }
echo "$BIG" | grep -q "soa-parallel-eligible" || { echo "FAIL: self op not marked soa-parallel-eligible"; exit 1; }
echo "$BIG" | grep -q "approaching the frontend literal wall" || { echo "FAIL: bound warning missing"; exit 1; }
echo "$BIG" | grep -q "std/store:new init with computed inserts" || { echo "FAIL: store-new escape missing from warning"; exit 1; }
echo "$BIG" | grep -q "bufbind external-buffer init" || { echo "FAIL: bufbind escape missing from warning"; exit 1; }

echo "=== PASS: kernel explain reports chosen-vs-form + bound warning per init site ==="
