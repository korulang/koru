#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../../../../.. && pwd)"
sweep=$(timeout 30 ./output 2>&1) || { echo "$sweep" >&2; exit 1; }
echo "$sweep"
[[ "$sweep" == "16777216 channel triples matched" ]]

# Check the emitted Int32 function against the same channel definition
# that the Pillow comparison compiles. No extra Lean files in the linker cwd.
report=$(
  {
    cat koru_lean_composite.lean
    cat "$root/examples/differential/composite.lean"
    cat <<'LEAN'

theorem byteComposite (c a b : Int32)
    (hc : 0 ≤ c.toInt ∧ c.toInt ≤ 255)
    (ha : 0 ≤ a.toInt ∧ a.toInt ≤ 255)
    (hb : 0 ≤ b.toInt ∧ b.toInt ≤ 255) :
    (koru_lean_composite c a b).toInt = channel (c.toInt * a.toInt) (255 - a.toInt) b.toInt := by
  have p0 := Int.mul_nonneg hc.1 ha.1
  have p1 := Int.mul_le_mul_of_nonneg_right hc.2 ha.1
  have q0 := Int.mul_nonneg (show 0 ≤ 255 - a.toInt by omega) hb.1
  have q1 := Int.mul_le_mul_of_nonneg_right (show 255 - a.toInt ≤ 255 by omega) hb.1
  unfold koru_lean_composite channel
  rw [Int32.toInt_div_of_ne_right _ _ (by decide)]
  simp only [Int32.toInt_add, Int32.toInt_mul, Int32.toInt_sub,
    show (255 : Int32).toInt = 255 by decide, show (127 : Int32).toInt = 127 by decide]
  have small (x : Int) (hx : 0 ≤ x ∧ x ≤ 2 * 255 * 255 + 127) : x.bmod (2^32) = x :=
    Int.bmod_eq_of_le (by omega) (by omega)
  rw [small (c.toInt * a.toInt) (by omega), small (255 - a.toInt) (by omega),
      small ((255 - a.toInt)*b.toInt) (by omega), small (_ * _ + _ * _) (by omega),
      small (_ + 127) (by omega)]
  rw [Int.tdiv_eq_ediv_of_nonneg (by omega)]

#print axioms byteComposite
-- Shift/add replacement of rounded division in the Zig variant.
theorem shiftDivide (n : Int) (lo : 0 ≤ n) (hi : n ≤ 65025) :
    (n + 128 + (n + 128) / 256) / 256 = (n + 127) / 255 := by
  omega

-- Hold the propositions fixed when the sidecar or proof bodies change.
-- A proof of True can have the same axiom report as an exact witness.
example (p q s t b k : Int) (lo : 0 ≤ b) (hi : b ≤ 255)
    (black : close p q s t 0 k) (white : close p q s t 255 k) :
    close p q s t b (k + 1) := allBackgrounds p q s t b k lo hi black white

example : close 0 1 254 254 0 0 ∧ close 0 1 254 254 255 0 ∧
    ¬ close 0 1 254 254 128 0 := tight

example (c a b : Int32) (hc : 0 ≤ c.toInt ∧ c.toInt ≤ 255)
    (ha : 0 ≤ a.toInt ∧ a.toInt ≤ 255) (hb : 0 ≤ b.toInt ∧ b.toInt ≤ 255) :
    (koru_lean_composite c a b).toInt =
      channel (c.toInt * a.toInt) (255 - a.toInt) b.toInt := byteComposite c a b hc ha hb

example (n : Int) (lo : 0 ≤ n) (hi : n ≤ 65025) :
    (n + 128 + (n + 128) / 256) / 256 = (n + 127) / 255 := shiftDivide n lo hi

#print axioms shiftDivide
LEAN
  } | lean +leanprover/lean4:v4.25.0 --stdin
) || { echo "$report" >&2; exit 1; }
echo "$report"
[[ "$report" == "'allBackgrounds' depends on axioms: [propext, Quot.sound]
'tight' does not depend on any axioms
'byteComposite' depends on axioms: [propext, Classical.choice, Quot.sound]
'shiftDivide' depends on axioms: [propext, Quot.sound]" ]]
