# Koru type identity — supermodel commission

**Tree pinned:** `recwar/collapse-land` @ `153f7978d` (2026-12-09). Every
file:line below was read against this tree the day this doc was written.

## The commission

Return a **type-system decision memo** naming the intended invariant for type
identity in Koru, plus a **regression matrix** we can pin as executable tests.
We will implement whatever you conclude; what we cannot produce locally is the
invariant itself, argued once, whole.

Do **not** return:

- a consumer-side workaround,
- a patch to the diagnostic wording,
- a local fix for one repro shape.

Any of those is a rejection of the commission, not a fulfillment. The failure
mode we are paying you to avoid is: five green repros and a type system that
disagrees with itself somewhere else.

## What Koru is, in the smallest possible paragraph

Koru is a compiled language whose compiler (`koruc`, written in Zig) is
metacircular: one invocation runs four stages — (A) parse + emit a compiler
pipeline as Zig, (B) build that backend, (C) the backend runs and performs the
real semantic checking (shape, flow, phantom obligations), (D) build the final
user binary. Types in Koru are base types optionally carrying **phantom state
qualifications**: `string` vs `string<open>` vs `*File<app/lib/fs:open!>` are
different types. A qualification may be module-stamped (`lib/fs:open`), and a
`<!state>` mark is a consume obligation, `<state!>` an issue, `<*>` the explicit
any-qualification wildcard, `<*@scoped>` a frame-confined borrow class.

## The falsified environmental alarm — read this first

This commission was almost framed as "compiler emits wrong qualification."
**That framing is dead.** The alarm that motivated it was a stale-backend-cache
artifact, measured and fixed at `153f7978d` (current HEAD):

- The backend compile cache key covered koru's own `src/` + `koru_std/`, the
  emitted backend sources, and the ABI — but **not the zig library tree** the
  backend build compiles against via `--zig-lib-dir` (the `koru_lib_overlay`,
  `.zig-cache/koru_lib_overlay`, symlinks into that tree; koru swaps one piece,
  `std/json/Stringify.zig`, zig 0.15.2 only — `src/emitter_helpers.zig:17540`).
- Consequence: a toolchain repoint or lib mutation keyed identically and the
  cache **served a stale backend indefinitely** — a backend whose semantic
  checker was built from *older* compiler sources. A KORU030 type-mismatch
  produced by such a backend is not evidence about the current compiler. The
  repro that fired the alarm (a four-line gate compiling as a relative import
  and failing as an absolute one, only under a five-commit integration union)
  is therefore **contaminated evidence**: it may reflect a real invariant
  violation, or only which compiler vintage the cache happened to serve.
- Fix landed and measured: first run against a mutated lib MISSes (rebuilds),
  second HITs — false hit gone, normal hit intact. The cache also fails loud:
  an unresolvable lib dir disables caching rather than serving a mismatch.

So: do not anchor on "compiler bug" *or* on the specific repro. The repro is
why we looked; what we found looking is the real commission below.

## The real question: what makes two types the same type?

Reading the checker pipeline end-to-end, **three different parts of the
compiler currently answer this question three different ways**, and each answer
is locally defensible. That is the hardest blocker in the toolchain.

### Answer 1 — the phantom flow checker: qualification is part of the type, but the module qualifier on the base type is not

`src/phantom_semantic_checker.zig`:

- A qualified argument into an unqualified parameter is a hard type mismatch
  (line ~4250): *"A qualifier is part of the type: an unqualified param names
  the PLAIN type — `string` is not `string<state>`."* Diagnostic emitted at
  line 4278: `argument 's' is qualified as 'T<state>' but parameter 'p'
  accepts only unqualified 'T' — declare '<*>' to accept any qualification`.
- Yet the base-type comparison `baseTypesMatch` (lines 1146-1160) **deliberately
  does not compare module qualifiers**. The long note at the check site
  (lines ~4572-4600) explains why, and states the cost: there is **no
  type→declaring-module map anywhere in the checker**, so
  `canonicalizeBaseType` stamps a bare type name with whichever module happened
  to be *writing* it. Comparing qualified forms produced 5 false positives on
  a measured board (2026-08-10), every one of the shape `input:*File` vs
  `app.lib.mipmap:*File` — same type, two writers. So the qualifier is ignored.
- The stated blind spot, verbatim from the note: two **different** types
  sharing one bare name across modules (`a:*Handle` vs `b:*Handle`) compare
  equal here and reach the backend, where Zig's nominal typing refuses them.
  "Closing that needs the type→declaring-module map that does not exist yet;
  until it does, the qualifier carries no information and comparing it only
  invents disagreements."

### Answer 2 — the obligation-fill desugar: base equality modulo module qualifier, phantom equality by module-stamped canonical form

`src/ast_transform.zig:1668-1740`:

- `unqualifiedBase` / `typeBasesEql` strip the module qualifier for base-type
  equality (`koru/vaxis:Style` and `Style` name the same decl — measured
  motivation: fields normalize the qualifier off while producer return types
  keep it).
- But the *phantom* half of the same comparison goes through
  `phantomCompatible` on canonicalized, module-stamped state names. The same
  type expression therefore has its base compared module-blind and its
  qualification compared module-strict — inside one predicate.

### Answer 3 — canonicalization: one module, one logical name, minted by load order

`src/canonicalize_names.zig:24-33`:

- After import resolution every dotted path gets a `module_qualifier`. Module
  **dedup is identity-keyed** (same canonical file = same module) but module
  **naming is spelling-keyed**: the emitted container name is the
  `logical_name` "minted from whichever import spelling the loader processed
  first" — an ordering artifact. Any other spelling resolving to the same file
  is rewritten to that logical name (230_008, `koru/metal` vs `libs/metal`).
- `canonicalizePhantomState` (`phantom_semantic_checker.zig:1163`) stamps
  phantom states to fully-qualified form (`*File[open]` in module
  `lib/fileops` → `*File[lib/fileops:open]`) — so state identity *is*
  module-qualified downstream, while base-type identity deliberately is not.

### The generative surface underneath all three: name-keyed identity

`src/type_registry.zig:24-35`: declared types are name-keyed identities minted
by declaration tors; "a stamped name (`box#i64`) carries monomorphized identity
in the name itself." Nominal distinctness checking (checker line ~4294) strips
qualifiers before comparing because "the registry keys BARE identities."
Monomorphization, nominal typing, module identity, and phantom qualification
are all encoded **in strings**, and every consumer of those strings chooses
independently which segments of the string are significant.

## The axes the invariant must cover, explicitly

1. **Qualification** — when is `T` the same type as `T<state>`? (Today: never,
   strictly — but see axis 2 for what `<state>` even is.)
2. **Module identity** — is the type's identity the declaring module, the
   importing spelling, the canonical file, or the load-order-minted logical
   name? Today: dedup says canonical file; naming says first spelling;
   comparison says neither.
3. **Overlays** — the zig-lib overlay made the backend cache lie for months
   because type checking runs in a *built artifact* whose inputs were
   under-keyed. Any invariant you propose must state what environment it is
   checkable in — a semantic invariant that cannot distinguish "current
   compiler" from "cached compiler" is unfalsifiable in practice.
4. **Generics / monomorphization** — identity-in-the-name (`box#i64`). Is
   `box#i64` a type or a spelling? If two modules independently mint the same
   stamped name, are they the same type?
5. **Canonicalization** — the pipeline position matters: canonicalize runs
   once, but passes before and after it see different string forms of the
   same type (checker line ~1122: "The qualifier can sit on either side of
   the `*` depending on whether the form was canonicalized here or written
   that way in source, so the last `:` is the only reliable seam"). An
   invariant that holds only post-canonicalization leaves every pre-canonical
   pass free to disagree.
6. **Path independence** — the original alarm shape: same program, absolute
   vs relative import path. Even with the cache fixed, nothing in the current
   design *entails* that import spelling cannot affect type identity — the
   logical-name minting is literally load-order-dependent.

## Questions the memo must answer

1. What is the intended type-identity invariant — one sentence, testable?
2. Is the correct repair a type→declaring-module map (the checker's own named
   gap), a canonical type identity object replacing stringly-typed comparison,
   or something else? What breaks each way?
3. Which of the three current answers is closest to correct, and which is
   actively wrong (as opposed to incomplete)?
4. Phantom states are module-stamped strings compared literally — `<a:open>`
   and `<b:open>` differ even if `a` and `b` alias one file. Is state identity
   module-relative, or is that an artifact of the same spelling-keyed naming?
5. What should happen today when two different types share a bare name across
   modules — the currently-stated blind spot? Backend refusal is the wrong
   layer for a Koru type error.
6. Is `<*>` (any-qualification wildcard) coherent under your invariant, or is
   it a hole in whatever you propose?

## The regression matrix ask

Enumerate the matrix of cases that must be pinned as executable tests —
positive and negative — across the six axes: same type imported under two
spellings in one program; absolute vs relative import of one module; a type
re-exported through a chain; same bare name in two modules (must refuse at the
Koru layer, not the backend); monomorphized stamped names minted in two
modules; qualified value into unqualified param (must refuse); unqualified
into `<*>`; alias-identity across canonicalization boundary. For each: the
expected verdict under your invariant, in one line, pinnable as a test header.

## Constraints

- No consumer workaround. Consumers do not shape around this; the compiler
  carries the fix.
- No diagnostic-wording patch. The wording is fine; the question is what the
  type system *means*.
- Koru is greenfield with no external clients. Breaking semantic cleanup is
  acceptable and preferred over compatibility shims.
- Surface spellings (`<*>`, `<!state>`, module:type syntax) are the author's
  and are not yours to redesign; the *semantics underneath them* is exactly
  what is being commissioned.
