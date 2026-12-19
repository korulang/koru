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
echo "$OUT" | grep -q "chosen = aos-serial" || { echo "FAIL: literal chosen=aos-serial missing"; exit 1; }
echo "$OUT" | grep -q "literal dataset 2 rows below the SoA threshold 8192" || { echo "FAIL: literal reason missing"; exit 1; }
echo "$OUT" | grep -q "kernel:init(world) — store-backed (SoA)" || { echo "FAIL: store init section missing"; exit 1; }
echo "$OUT" | grep -q "layout = soa" || { echo "FAIL: soa layout row missing"; exit 1; }
echo "$OUT" | grep -q "chosen = store-soa" || { echo "FAIL: store chosen=store-soa missing"; exit 1; }
echo "$OUT" | grep -q "soa-parallel-eligible" || { echo "FAIL: self parallel eligibility missing"; exit 1; }
echo "$OUT" | grep -q "soa-serial" || { echo "FAIL: pairwise serial backend missing"; exit 1; }
echo "$OUT" | grep -q "other={x,mass,vx}" || { echo "FAIL: pairwise other-field profile missing"; exit 1; }

echo "=== PASS: kernel explain reports chosen-vs-form + op profile for both init forms ==="
