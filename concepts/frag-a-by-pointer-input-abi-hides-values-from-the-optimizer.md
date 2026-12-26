---
type: belief
id: frag-a-by-pointer-input-abi-hides-values-from-the-optimizer
provenance: Lane K optalloc commission 2026-12-26 — binarytrees 0.76 gap decomposed by asm census + a malloc-patched probe; the pointer-Input handler ABI was blocking LLVM's right-spine tail-call transform on `check`
ts: 2026-12-26
---

# A by-pointer Input ABI hides field values from LLVM; a register-param ABI exposes them (belief)

Koru tors lower `handler(*const Input)` — every call site builds the
Input aggregate on the stack and the callee reloads fields through the
pointer. For a self-recursive tor like binarytrees' `check(t: ?*Node)`,
that shape is not just marshalling overhead: it is opaque to LLVM's
tail-recursion elimination. The same function body emitted as
`impl(t: ?*Node) -> i64` self-recursion IS recognized — the right spine
becomes a `cbnz` back-edge with one `bl` for the left descent, identical
to the C reference's `_check`.

The scalar-param inline shim (`__koru_handler_impl`) existed for exactly
this reason but was gated to int/float/bool fields — a whitelist
conservatism, not a measured refusal. Pointer types are equally
single-word: `?*T` is the pointer with null, `*const T`/`[*]T` are one
register. Phantom tags (`<!owned>`, `<*>`) are compile-time ownership
metadata erased before emission; they disqualify nothing at runtime.

Measured on binarytrees (ReleaseFast, arm64, oracle 19659600 both ways):
widening the gate to word-ABI fields moved 493.2ms → 475.4ms and gave
`check` the same right-spine loop C has. The remaining ~105ms gap was
priced separately: patching the emitted `std.heap.c_allocator.create`
call to `malloc` lands at C parity (369.8 vs 373.2ms) — that residue
lives inside Zig std's allocator path invoked from verbatim `|zig`
proc bodies, outside the emit seam's reach.

## Boundary conditions (stated, so the belief stays falsifiable)

- Only SINGLE-WORD types qualify. Slices, non-pointer optionals, and
  aggregates are two+ words or aggregates — they keep the by-pointer
  Input. The predicate is on the emitted Zig type spelling, and impl
  params must go through `writeFieldType` so module/phantom-qualified
  spellings match the Input field exactly.
- This does not make every recursive tor loop: `make`'s two
  non-tail recursive calls feeding `mint-node` cannot TCO in any ABI —
  parity with C there is already structural.
- The win is LLVM's, not ours: the emitter's job is to stop hiding
  values behind memory. Whether LLVM then fires TRE/SROA is its call —
  verified per shape by disassembly, never assumed.

## Consequences

- Event-handler ABI is an optimization surface, not just a calling
  convention. Any emission choice that routes values through memory
  (by-pointer structs, out-params, stack slots) can disable downstream
  scalar optimizations; census the asm before blaming the algorithm.
- "The type is not a scalar" is not a reason to exclude a field from
  register ABI — ask whether the emitted Zig type is one machine word.
- When a benchmark gap survives an emit-seam fix, price the residue at
  the next layer down (stdlib call, libc call) with a patched-probe
  binary before declaring the mechanism unreachable.
