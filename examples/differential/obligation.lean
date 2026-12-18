import Lean.Data.Json

inductive Step where
  | acquire
  | item (i : Nat)
  | release (n : Nat)

open Step

def trace (n : Nat) : List Step :=
  acquire :: (List.range n).map item ++ [release n]

def released : Step → Bool
  | release _ => true
  | _ => false

theorem releaseOnceLast (n : Nat) :
    (trace n).filter released = [release n] ∧ (trace n).getLast? = some (release n) := by
  have noRelease (xs : List Nat) : (xs.map item).filter released = [] := by
    induction xs with
    | nil => rfl
    | cons i xs ih => simp [released, ih]
  constructor
  · simp [trace, List.filter_append, noRelease, released]
  · change ((acquire :: (List.range n).map item) ++ [release n]).getLast? = _
    exact List.getLast?_concat ..

def render : Step → String
  | acquire => "A"
  | item i => s!"I{i}"
  | release n => s!"R{n}"

def main : IO Unit := do
  let some raw ← IO.getEnv "KORU_REPLAY" | throw (IO.userError "missing KORU_REPLAY")
  let json ← IO.ofExcept (Lean.Json.parse raw)
  let counts : List Nat ← IO.ofExcept (Lean.fromJson? json)
  for n in counts do
    if n > 256 then throw (IO.userError "count exceeds 256")
    IO.println (Lean.toJson (String.join ((trace n).map render))).compress
