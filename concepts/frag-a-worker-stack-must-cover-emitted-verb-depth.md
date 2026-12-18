---
type: belief
id: frag-a-worker-stack-must-cover-emitted-verb-depth
provenance: 2026-12-07 — spike3 carw feathers (14,419 emitted verbs) SIGILL'd the backend; lldb showed EXC_BAD_ACCESS stack overflow in emitter_helpers.continuationsHaveReturnSwitchUnemittable
ts: 2026-12-07
---

# A worker stack must cover emitted-verb depth, and that depth is unbounded (belief)

The backend already ran its compile on a spawned worker — `Thread.spawn` with
a 512MB stack in the emitted `backend_main_impl` template — added precisely
because "the default main-thread stack (8MB on macOS) overflows at ~800
chained verbs." The carve-out was written as if 512MB were headroom, not a
bound. It is a bound, and emitted-verb count walks straight into it: each
verb nests continuation levels (~30 frames per verb measured on carw's
14,419), so 512MB died at roughly half that depth.

Two rulings fall out:

- **Stack size is a function of input size, not a constant.** Any fixed
  worker stack is a latent crash with a threshold. 4GB is the current
  answer, chosen as lazy-committed virtual space — the cost of a bigger
  number is address space, not resident memory. When a scene grows past
  it, the fix is not another bump: it is making the recursive walks
  iterative (one already is — `continuationsHaveReturnSwitchUnemittable`
  is DFS-on-an-explicit-stack now) or bounding continuation depth at
  emission.
- **The main-thread wrap matters independently.** `mainImpl` now runs on
  the same 4GB worker: the frontend's own transform/emission walks the
  same chains, so koruc-the-driver had the identical latent crash even
  though only the backend binary had been observed dying.

Open question: how deep can a *legitimate* consumer go? The honest answer
is "unbounded" — a scene generator emitting N verbs produces N-deep
chains. Iterative emission is the real fix; the stack is the guard rail.
