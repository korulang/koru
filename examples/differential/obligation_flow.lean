import Std

/- A finite continuation tree after resolving bindings and disposal targets.
   IDs distinguish bindings even when payloads coincide. Each live binding
   has one available terminal disposer. No transfer or alias.
   Resumption is modeled separately by composing completed local traces. -/
namespace Obligation

inductive Act where
  | issue (id : Nat)
  | borrow (id : Nat)
  | spend (id : Nat)
  deriving DecidableEq, Repr

inductive Flow where
  | stop
  | step (op : Act) (next : Flow)
  | fork (left right : Flow)

open Act Flow
abbrev Live := List Nat

-- A source checker may defer outstanding releases at a terminal.
def check (auto : Bool) (live : Live) : Flow → Bool
  | stop => auto || live.isEmpty
  | step (issue i) k => !(live.contains i) && check auto (i :: live) k
  | step (borrow i) k => live.contains i && check auto live k
  | step (spend i) k => live.contains i && check auto (live.erase i) k
  | fork l r => check auto live l && check auto live r

def cleanup : Live → Flow
  | [] => stop
  | i :: rest => step (spend i) (cleanup rest)

-- The insertion pass rewrites leaves. It does not decide validity.
def insert (live : Live) : Flow → Flow
  | stop => cleanup live
  | step (issue i) k => step (issue i) (insert (i :: live) k)
  | step (borrow i) k => step (borrow i) (insert live k)
  | step (spend i) k => step (spend i) (insert (live.erase i) k)
  | fork l r => fork (insert live l) (insert live r)

theorem cleanupChecks (live : Live) : check false live (cleanup live) = true := by
  induction live with
  | nil => rfl
  | cons i rest ih => simp [check, cleanup, ih]

-- Both directions matter. Insertion cannot repair a double spend.
theorem insertionExact (f : Flow) (live : Live) :
    check false live (insert live f) = check true live f := by
  induction f generalizing live with
  | stop => simp [insert, check, cleanupChecks]
  | step op k ih => cases op <;> simp [check, insert, ih]
  | fork l r il ir => simp [check, insert, il, ir]

-- One Boolean per binary exit. Missing choices select the left branch.
def run : Flow → List Bool → List Act
  | stop, _ => []
  | step op k, bits => op :: run k bits
  | fork _ r, true :: bits => run r bits
  | fork l _, _ :: bits => run l bits
  | fork l _, [] => run l []

-- An independent small-step specification. No rule for a borrow or
-- spend without a live binding, or for returning with outstanding debt.
inductive Safe : Live → List Act → Prop where
  | done : Safe [] []
  | acquire : i ∉ s → Safe (i :: s) xs → Safe s (issue i :: xs)
  | read : i ∈ s → Safe s xs → Safe s (borrow i :: xs)
  | release : i ∈ s → Safe (s.erase i) xs → Safe s (spend i :: xs)

theorem sound (f : Flow) (s : Live) (h : check false s f = true) (bits : List Bool) :
    Safe s (run f bits) := by
  induction f generalizing s bits with
  | stop =>
    simp [check] at h
    subst s
    exact .done
  | step a k ih =>
    cases a <;> simp [check] at h
    · exact .acquire h.1 (ih _ h.2 bits)
    · exact .read h.1 (ih _ h.2 bits)
    · exact .release h.1 (ih _ h.2 bits)
  | fork l r il ir =>
    simp [check] at h
    cases bits with
    | nil => exact il _ h.1 []
    | cons b bs =>
      cases b
      · exact il _ h.1 bs
      · exact ir _ h.2 bs

theorem complete (f : Flow) (s : Live) (h : ∀ bits, Safe s (run f bits)) :
    check false s f = true := by
  induction f generalizing s with
  | stop =>
    have hs : Safe s [] := h []
    cases hs
    rfl
  | step op k ih =>
    have hs : Safe s (op :: run k []) := h []
    cases hs <;> simp only [check, Bool.and_eq_true] <;>
      refine ⟨by simp_all, ih _ ?_⟩ <;> intro bits <;>
      have ht := h bits <;> rw [run] at ht <;> cases ht <;> assumption
  | fork l r il ir =>
    simp only [check, Bool.and_eq_true]
    exact ⟨il s (fun bits => h (false :: bits)), ir s (fun bits => h (true :: bits))⟩

theorem acceptance (f : Flow) (s : Live) :
    check true s f = true ↔ ∀ bits, Safe s (run (insert s f) bits) := by
  rw [← insertionExact]
  exact ⟨sound _ _, complete _ _⟩

theorem Safe.balance {s : Live} {xs : List Act} (h : Safe s xs) (id : Nat) :
    xs.count (spend id) = s.count id + xs.count (issue id) := by
  induction h with
  | done => simp
  | @acquire s i xs _ _ ih =>
    by_cases e : i = id <;> simp [ih, e, Nat.add_assoc, Nat.add_comm]
  | read _ _ ih => simp [ih]
  | @release s i xs hi _ ih =>
    by_cases e : i = id
    · subst i
      have pos := List.count_pos_iff.mpr hi
      simp [ih, List.count_erase_self]
      rw [Nat.add_right_comm, Nat.sub_add_cancel pos]
    · simp [ih, List.count_erase, e]

theorem cleanupTrace (s : Live) (bits : List Bool) :
    run (cleanup s) bits = s.map spend := by
  induction s with
  | nil => rfl
  | cons i rest ih => simp [cleanup, run, ih]

-- Newest binding first. This fold observes only the chosen source path.
def update (s : Live) : Act → Live
  | issue i => i :: s
  | borrow _ => s
  | spend i => s.erase i

-- A balanced rewrite that silently deletes work is still wrong.
-- The suffix releases only the remaining bindings, newest first.
theorem preserves (f : Flow) (s : Live) (bits : List Bool) :
    run (insert s f) bits = run f bits ++ ((run f bits).foldl update s).map spend := by
  induction f generalizing s bits with
  | stop => exact cleanupTrace s bits
  | step a k ih =>
    cases a <;> simp [insert, run, update, ih]
  | fork l r il ir =>
    cases bits with
    | nil => exact il s []
    | cons b bs =>
      cases b
      · exact il s bs
      · exact ir s bs

theorem everyExit (f : Flow) (h : check true [] f = true) (bits : List Bool) :
    Safe [] (run (insert [] f) bits) ∧
    ∀ id, (run (insert [] f) bits).count (spend id) =
          (run (insert [] f) bits).count (issue id) := by
  have valid := sound (insert [] f) [] (by rw [insertionExact, h]) bits
  exact ⟨valid, fun id => by simpa using valid.balance id⟩

-- A handler checked in isolation may be called with other debts live.
-- Local IDs must be fresh with respect to those outer bindings.
theorem Safe.frame {s outer : Live} {xs tail : List Act}
    (valid : Safe s xs) (rest : Safe outer tail)
    (fresh : ∀ i ∈ outer, issue i ∉ xs) :
    Safe (s ++ outer) (xs ++ tail) := by
  induction valid with
  | done => exact rest
  | @acquire s i xs absent _ ih =>
    apply Safe.acquire
    · have outside : i ∉ outer := fun mem => fresh i mem (by simp)
      simp [absent, outside]
    · exact ih (fun j mem h => fresh j mem (List.mem_cons_of_mem _ h))
  | read mem _ ih =>
    exact .read (List.mem_append_left _ mem)
      (ih (fun j m h => fresh j m (List.mem_cons_of_mem _ h)))
  | release mem _ ih =>
    apply Safe.release (List.mem_append_left _ mem)
    rw [List.erase_append_left _ mem]
    exact ih (fun j m h => fresh j m (List.mem_cons_of_mem _ h))

-- Each delivery may choose a different path. The producer can resume
-- zero or arbitrarily many finite times with its outer debts intact.
theorem resumptions (handler : Flow) (valid : check true [] handler = true)
    (outer : Live) (tail : List Act) (rest : Safe outer tail)
    (fresh : ∀ bits i, i ∈ outer → issue i ∉ run handler bits)
    (deliveries : List (List Bool)) :
    Safe outer ((deliveries.flatMap (run (insert [] handler))) ++ tail) := by
  induction deliveries with
  | nil => exact rest
  | cons bits more ih =>
    rw [List.flatMap_cons, List.append_assoc]
    apply Safe.frame (everyExit handler valid bits).1 ih
    intro i mem
    rw [preserves]
    simp [fresh bits i mem]

def arm : Nat → Flow
  | 0 => stop
  | n + 1 => step (spend 0) (arm n)

def specimen (left right : Nat) : Flow :=
  step (issue 0) (fork (arm left) (arm right))

-- Two handles, one disposer. Left spends the older handle explicitly.
-- Right defers both to terminal cleanup.
def paired : Flow :=
  step (issue 5) (step (issue 7) (fork (step (spend 5) stop) stop))

def releases (xs : List Act) : List Nat :=
  xs.filterMap (fun | spend id => some id | _ => none)

end Obligation

open Obligation

-- Rows for the same compiler experiment in ordinary and rewritten flows.
def main : IO Unit := do
  let pair := insert [] paired
  if !check false [] pair then throw (IO.userError "pair rejected")
  for bit in [false, true] do
    let ids := releases (run pair [bit])
    IO.println (String.intercalate " " (ids.map toString))
  for auto in [false, true] do
    for left in [:3] do
      for right in [:3] do
        let f := specimen left right
        let ok := check false [] (if auto then insert [] f else f)
        IO.println s!"{auto} {left} {right} {ok}"
