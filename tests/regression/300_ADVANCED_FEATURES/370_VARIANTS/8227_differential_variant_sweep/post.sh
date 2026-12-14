#!/usr/bin/env bash
set -euo pipefail

# Check the definition emitted for this run. Keep the theorem off the linker's
# path because the variant build compiles every *.lean in this directory.
# Match the toolchain used by the Lean variant build in src/main.zig.
report=$(
  {
    cat koru_lean_compute.lean
    cat <<'LEAN'

theorem exactDouble (x : Int32) :
    (koru_lean_compute x).toInt = 2 * x.toInt ↔
    -1073741824 ≤ x.toInt ∧ x.toInt ≤ 1073741823 := by
  constructor
  · intro h
    have lo := (koru_lean_compute x).le_toInt
    have hi := (koru_lean_compute x).toInt_lt
    omega
  · intro h
    rw [koru_lean_compute, Int32.toInt_mul, show (2 : Int32).toInt = 2 by decide, Int.mul_comm x.toInt]
    apply Int.bmod_eq_of_le <;> omega

-- Check the statement independently of the proof dependency report.
example (x : Int32) :
    (koru_lean_compute x).toInt = 2 * x.toInt ↔
    -1073741824 ≤ x.toInt ∧ x.toInt ≤ 1073741823 := exactDouble x

#print axioms exactDouble
LEAN
  } | lean +leanprover/lean4:v4.25.0 --stdin
) || { printf '%s\n' "$report" >&2; exit 1; }
printf '%s\n' "$report"

# A successful Lean exit alone permits sorry. Pin the reviewed dependencies.
[[ "$report" == "'exactDouble' depends on axioms: [propext, Classical.choice, Quot.sound]" ]]
