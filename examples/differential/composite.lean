-- A straight-alpha channel over an opaque background. The numerator
-- before rounding is p + s*b, with p = color*alpha and s = 255-alpha.
def channel (p s b : Int) : Int := (p + s*b + 127) / 255

theorem endpointBound (p q s t b k : Int) (lo : 0 ≤ b) (hi : b ≤ 255)
    (black : channel p s 0 ≤ channel q t 0 + k)
    (white : channel p s 255 ≤ channel q t 255 + k) :
    channel p s b ≤ channel q t b + k + 1 := by
  unfold channel at *
  by_cases h : s ≤ t
  · have hmul := Int.mul_le_mul_of_nonneg_right h lo
    omega
  · have hmul := Int.mul_le_mul_of_nonneg_left hi (show 0 ≤ s - t by omega)
    rw [Int.sub_mul, Int.sub_mul] at hmul
    omega

def close (p q s t b k : Int) : Prop :=
  channel p s b ≤ channel q t b + k ∧ channel q t b ≤ channel p s b + k

theorem allBackgrounds (p q s t b k : Int) (lo : 0 ≤ b) (hi : b ≤ 255)
    (black : close p q s t 0 k) (white : close p q s t 255 k) :
    close p q s t b (k + 1) := by
  exact ⟨by have h := endpointBound p q s t b k lo hi black.1 white.1; omega,
         by have h := endpointBound q p t s b k lo hi black.2 white.2; omega⟩

-- Alpha 1, colors 0 and 1. Equal endpoints can differ at gray 128.
theorem tight :
    close 0 1 254 254 0 0 ∧ close 0 1 254 254 255 0 ∧
    ¬ close 0 1 254 254 128 0 := by
  unfold close channel
  decide

#print axioms allBackgrounds
#print axioms tight

-- Emit a table in background, alpha, color order, one byte per result.
def main : IO Unit := do
  let stdout ← IO.getStdout
  for b in [:256] do
    let mut row := ByteArray.emptyWithCapacity 65536
    for a in [:256] do
      for c in [:256] do
        let value := channel (Int.ofNat (c * a)) (255 - (a : Int)) b
        if value < 0 || value > 255 then throw (IO.userError "channel out of range")
        row := row.push value.toNat.toUInt8
    stdout.write row
