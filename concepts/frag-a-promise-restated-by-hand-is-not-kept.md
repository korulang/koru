---
type: belief
id: frag-a-promise-restated-by-hand-is-not-kept
provenance: the variant-seam wrapper work, 2026-12 — Lars asked why an |llvm body rewrites the `define` line when the tor already declares everything it says
ts: 2026-12-13
---

# A promise restated by hand inside the artifact is not kept (belief)

The variant seam's contract — the tor's name, fields, return type — was
always machine-readable. Yet the first object-linked legs made the user
restate it: `|llvm` bodies hand-wrote `define i32
@koru_llvm_compute(i32 %0) {`, `|mlir` bodies the `func.func` header,
`|lean` bodies the `@[export]` attribute and the `def` line — mangled
symbol names included, which is the compiler's own namespace leaking
into user text.

The failure mode this admits is the worst kind: a wrong hand-written
signature is **silent ABI garbage** — it compiles, it links, it runs,
and the corruption is in the calling convention where no type system
sees it. The obvious next rung was signature *verification* — check the
user's `define` against the contract. Verification is the wrong shape.
It leaves the user holding the ABI together by hand and then grades
them on it; the mismatch remains possible, merely detected earlier.

**Generation removes what verification checks.** The toolchain emits
the wrapper from the tor — the user writes the interior, the signature
does not exist in user text, and the failure mode dies at the root
rather than at a checkpoint. This is the same shape as
[[frag-the-host-is-an-emission-detail]] one level down: semantics the
contract already owns must be emitted by the toolchain, not re-declared
per body. It is also the seam's own proof: `|zig` bodies were always
body-only — the contract supplied name, params, return — which means
the foreign legs had *degenerated* from the design, not extended it.
The documentary `|english` leg, pure prose with zero ABI, was
accidentally closer to the ideal than the executable ones.

The honest boundary, and it is a design ruling not an oversight: a body
that is genuinely a compilation unit — multiple defs, globals, runtime
init — cannot be the interior of one function. Verbatim whole-unit
bodies remain legitimate where the language demands more than one
function; which form a body takes is a property of the language, not a
deficiency. Koru proc decls are currently wrap-only; whether they admit
the verbatim form is an open ruling, with Stage-C transforms as the
only whole-unit escape today.

The residue worth carrying: per-target type tables are where honesty
gets tested. Lean's `Float` is f64-only, so a Koru `f32` field has no
honest Lean type — the table refuses loudly rather than coercing
silently. A generated wrapper that lies about types is the same silent
ABI garbage wearing a newer costume; refusal is the only honest
generated answer when the mapping does not exist.

Pins: 8222/8225 (interior-only bodies compile and run), 8226 (the
multi-branch refusal — the one shape the scalar channel cannot express,
loud instead of silently mistagged), 8227 (the differential sweep that
the seam's second column exists to feed).
