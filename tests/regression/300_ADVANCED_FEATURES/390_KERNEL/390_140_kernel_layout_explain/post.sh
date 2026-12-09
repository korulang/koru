#!/bin/bash
# The kernel explainer reports, per std/kernel:init site, the layout and
# iteration strategy emission actually chooses (init FORM is the choice)
# plus each op's self/other field-access profile and store-mode backend
# legality. Assert both forms render: literal -> AoS serial, store -> SoA.
set -e

echo "=== koruc input.k explain ==="
OUT=$(koruc input.k explain 2>&1)
echo "$OUT"

echo "$OUT" | grep -q "std/kernel" || { echo "FAIL: report title missing"; exit 1; }
echo "$OUT" | grep -q "kernel:init(Body) — literal dataset (AoS)" || { echo "FAIL: literal init section missing"; exit 1; }
echo "$OUT" | grep -q "layout = aos" || { echo "FAIL: aos layout row missing"; exit 1; }
echo "$OUT" | grep -q "kernel:init(world) — store-backed (SoA)" || { echo "FAIL: store init section missing"; exit 1; }
echo "$OUT" | grep -q "layout = soa" || { echo "FAIL: soa layout row missing"; exit 1; }
echo "$OUT" | grep -q "soa-parallel-eligible" || { echo "FAIL: self parallel eligibility missing"; exit 1; }
echo "$OUT" | grep -q "soa-serial" || { echo "FAIL: pairwise serial backend missing"; exit 1; }
echo "$OUT" | grep -q "other={x,mass,vx}" || { echo "FAIL: pairwise other-field profile missing"; exit 1; }

echo "=== PASS: kernel explain reports layout + op profile for both init forms ==="
