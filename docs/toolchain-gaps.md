# Toolchain Gaps & Friction — consumer-reported

Found by `koru-rive` (a `.riv` decoder/player exercising Koru hard, 2026-11-16,
turns ~8–176) plus arbiter-seat notes and the 2026-11-29 oshun agent-seat
ergonomics report (`docs/inbox/2026-11-29-koru-ergonomics-from-an-agent-seat.md`,
items 17–20 below). Each entry: what was hit, why it
mattered, what the fix probably is. Ordered roughly by how much session time
each cost. These are friction/gap reports, not rulings — several may already
be known; filing them so they don't get re-derived per consumer.

## 1. Emitted-Zig diagnostics name the wrong file

`error: unused local constant` points at `output_emitted.zig:2620`, not the
`.kz` source site. Every emission-strictness failure costs a detour through
generated code to map back. Fix direction: emitted diagnostics should carry
the source span (or at least the `.kz` line) alongside the zig line — a
`// src: index.kz:2613` marker per emitted decl would collapse the hunt.

**LANDED 2026-11-29 — the reader now exists.** `EmittedDiagRemap.stderr`
in `src/emitter_helpers.zig` post-processes stage-D stderr at the two
`zigChildTermOrExit` call sites in `compiler.materialize-build.kz`: it
scans each diagnosed `.zig` file
for `// >>> FLOW/BRANCH/PROC` markers (already emitted unconditionally by
visitor_emitter/emitter_helpers — no emitter change needed), takes the
nearest preceding marker per `file.zig:line:col` diagnostic, and emits a
`note[koru]: <file>:<line> <label>` line ahead of it. Files without
markers pass through untouched; every failure path falls back to the
untranslated text. Pinned by
`tests/regression/200_COMPILER_FEATURES/230_EMITTER/230_036_emitted_zig_
diag_maps_to_koru_span` (MUST_ERROR + expected_error `input.kz:14`).
Granularity ceiling as designed: decl/branch level — expression codegen
(codegen_utils.zig) still threads no locations, so intra-flow errors land
on the enclosing flow/branch, not the exact statement. Note the pin-shape
lesson: `EXPECT=BACKEND_COMPILE_ERROR` bare marker green-lights ANY
non-KORU backend error, so feature pins on this path must NOT carry that
marker or the pin is advisory-only.

Hit again 2026-11-29 by a second independent consumer (oshun seat, no prior
Koru experience): 9 of its compile failures were unmapped emitted-Zig errors —
local shadowing, `comptime_int depends on runtime control flow`, discarded
error set, struct-type mismatch — each resolved only by reading
`output_emitted.zig`. The `>>>` markers were present in the file it read —
they just don't answer a compiler diagnostic on their own. Two consumers in
two weeks makes this the top emit-boundary investment, not a nice-to-have.

## 2. Unused bindings are hard errors in emitted Zig

`const gapU: f32 = …` declared-but-unused → emitted-zig
`error: unused local constant` → whole build fails. Reasonable strictness,
but Koru should either auto-discard provably-unused locals or diagnose at
the `.kz` level with a teaching message ("unused binding — prefix `_` or
drop it"). Hit once directly (arbiter rebuilt `inspect3`), hit repeatedly by
t47.

## 3. Integer-width coercion is a recurring tax

`usize`/`i64`/`u64`/`u16` mismatches between prop accessors, literals, and
`{d}` print formats break emission repeatedly:

- `propU` returns `u64`/`i64`; `{d}` print wants a specific width → needs
  `@intCast`/`@as` guessing.
- `abIdx: i64` vs `usize` object indices → `const sm`/`@as(usize,@intCast())`
  comparisons broke emission twice.
- `p.key` `u16` vs literal/`be16` return width in `hmtxAdvance`.

Each was a one-line fix but there were ~6 of them. Fix direction: Koru int
types should coerce like the source language promises (or the prop accessors
should return the width the consumer expects, documented).

## 4. Optional/unwrap and shadow-capture emission breaks

`sfntFind(...).?` unwrap, unused-var patterns, `o,i`→`to,ti` shadow-capture
renames — all broke emission in `emitTextDraw`/`collectDrawsText` before
compiling. Same class: the emitter produces zig that its own frontend
would reject; each needs an emitted-line read + manual cast/rename.

## 5. Brace/`else` adjacency and inline-surgery fragility

Unbraced `if…else if` chains break zig's `} else` adjacency rule; block
surgery (nested `emitOps` inside a helper) twice broke brace balance and
once clipped `owningArtboard` into a comment — silently changing semantics
(a Triangle leaked into every section). The last one is the dangerous kind:
emission succeeded, output was wrong. Fix direction worth considering:
emitted zig should be re-parsed/verified before linking, or block-structured
edits should be safer by construction.

## 6. `for` is top-level-only (KORU010)

`for` loops are illegal inside tor bodies and chain arms. Stream consumption
therefore *must* use continuation-yield tors (`! op Rec` / `| done`) — a real
design, but the teaching surface doesn't show it early enough; t47 spent
several turns discovering the wall. Fix direction: document the yield
pattern as THE iteration idiom in the tutorial/by-example corpus, with a
nested-consumption example (yield inside a `| arm`).

## 7. Yield-inside-branch-arm nesting unclear

`! o` / `| done` inside a `| loaded r` arm kept hitting KORU010 subflow
indentation rules; no corpus example of a yield continuation nested inside
another arm exists. Whether it's expressible at all is unverified — the
workaround hunt produced the `.kz` package route instead. Needs either a
ruling (expressible → document the shape) or a pinned gap.

## 8. ~~`match` is not a surface expression~~ — RULED: design, not a gap

`match o.kind` parses as a tor call → `unknown tor 'kztest:match'`.
**Lars ruling (2026-11-16):** `match` doesn't exist *by design* — Koru has
no enums or tagged unions yet, so there's nothing for `match` to dispatch
over. The multi-branch surface is `cond`. Refiled as DOC, not DESIGN-gap:
the consumer-pattern docs should show `cond` for kind-dispatch (9 op kinds
in the Rive probe) so the next consumer doesn't grep for `match`.

## 9. `.kz` host-embedding `~` prefix friction

Every Koru construct in `.kz` needs `~` (`~import`, `~pub tor`, `~var`).
Bare identifiers in Koru bodies resolve as tor calls — `~var h: i64` is
legal module state but `h` bare → `unknown tor 'kztest:h'`; module vars
may need `$mod.` qualification (unverified). Undiscoverable without
corpus archaeology. Fix direction: a `.kz` syntax cheat-sheet in the
tutorial + better error text ("did you mean `$mod.h` or a tor call?").

## 10. `.k` vs `.kz` capability split is invisible

`~pub tor`/`~proc|zig` are `.kz`-package-only — pure `.k` files reject `~`
(PARSE003). The collection-return ABI (`-> [][:0]u8` across a zig-proc
boundary) was only testable after discovering this. Consumers can't tell
from the file extension what language level they're in. Fix direction:
docs + maybe a diagnostic naming the package requirement.

## 11. Sentinel-terminated collections (`[:0]T`) — spelling is a trap

`-> [][:0]u8` means list-of-sentinel-strings, not "list returning a
sentinel buffer" — signature confusion cost a compile cycle. And `[:0]u8`
requires NUL-termination: buffers ending in `\n` fail; the
`[]u8 → [:0]u8` cast form (`z[0..z.len-1 :0]` or pointer-cast) is
undocumented. Fix direction: one doc example of the sentinel-return
pattern end-to-end.

## 12. Chain result-binding forms are tribal knowledge

`|> tor(...) : out` mid-chain → SHAPE002. `| out` pipe-label is the legal
form. `| loaded r` binds only within its arm — downstream calls must chain
inside the same arm. Three separate discoveries, each a compile cycle.
Fix direction: a "chain binding" section in the tutorial showing the
three legal forms side by side.

## 13. Corpus has no consumer-pattern examples for streams/collections

`args.k` has `-> [][:0]u8`, `path_probe.k` has `| surf s`, but nothing
shows: yield-consume a tor stream inside another arm · return records
across a zig-proc boundary · dispatch on a record field. Every one of
these was reverse-engineered from parser errors. Fix direction: a
`by-example/` consumer-patterns page — the corpus is rich on language
features, thin on "how do I actually build a consumer."

## 14. `std.debug.print` → stderr silently

All diagnostic dump output goes to stderr; `2>/dev/null` kills it with no
warning. Cost ~6 turns of t47 hunting a "dump-mode gate" that was actually
a 0-byte binary + stderr redirect. Minor, but for a teaching surface:
dump/inspect modes should document their output channel, or offer a
stdout flag.

## 15. No `cond`/block-bodied Koru tor examples in corpus

Every `~pub tor` in `koru_std` pairs with `~proc|zig`; no example of a
`name = <chain>` tor body surfaced (though compile-test shows `~t = <chain>`
is legal). If-expression branches holding chains and `~var` mutation inside
bodies were still unverified at filing time. The dispatch problem (9 op
kinds) is exactly where `cond` earns its keep — and per the ruling above,
`cond` (not `match`) is the surface to teach.

---

### Notes for whoever fixes these

- Items 1–5 are all "emitter produces zig the frontend would reject, or
  diagnostics don't map back" — arguably one root cause: the emitted-zig
  boundary needs source-span provenance.
- Items 6–9, 15 are syntax-surface gaps — each has a minimal repro in
  `/tmp/kztest`-style scratch or was pinned by compile-test this session.
- Items 10–13 are documentation/teaching-surface gaps — cheapest fixes,
  highest leverage for the next consumer.
- Item 14 is minor but bit hard because it looked like a language gate.
---

### 16. `.kz` tor calls: mixed bare+labeled args can collapse to KORU080 "requires input" for EVERY param

Measured 2026-11-16 (oshun `components/rive_card.kz`, 8-param tor whose
first param is a phantom `*Frame<frame>`): calling
`rive-card(f, path: "...", ab: 18, fr: 8, x: 0.0, y: 0.0, w: 640.0, h: 640.0)`
from a `.k` file reports KORU080 on all eight inputs — "declared with no
default and no `?`, and this call does not supply it" — as if the arg
list never bound. Same file, same call shape as working gallery calls
(`libs/components/dome:dome(win: w, f, tex: ...)`, labeled-then-bare).

Isolated facts:
- `f: f` (same-name label) -> PARSE005 "redundant explicit label".
- bare `f` alone -> parses, but whole call reports KORU080 on every param.
- all-labeled (`f: fv` with distinct name) compiles in the 1-param repro.
- `path: av[1]` (slice index) as a labeled arg value did NOT reproduce in
  isolation — earlier attribution was wrong; the trigger is the
  bare-phantom-first + labeled-rest combination on a multi-param `.kz`
  tor, or something in the callee body degrading signature resolution.

Repro: `oshun/canvas/tests/rive_card_test.k` +
`oshun/components/rive_card.kz` (uncommitted at filing).

Update (same session, deeper isolation): trivial body
(`~rive-card = draw.rect(...)`) AND removal of `~import kr/rive` +
`~import probe` still produce KORU080-all — the degradation is in the
param signature or call binding itself, not the callee body or imports.
All-labeled args bind fine on scalar-param `.kz` tors; the failing
shape is specifically a phantom-first-param tor called with
labels + trailing bare `f` pun from inside a `! frame f` arm.
Working reference: `libs/components/dome:dome(win: w, f, tex: ...)` —
labeled `win:` FIRST, then bare `f`, then labels — i.e. bare pun may
need to follow at least one labeled arg, or phantom-param position
matters. Next isolation: reorder rive-card params so a labeled param
precedes `f`, or call `rive-card(win-less equivalent)` matching dome's
exact arg order.

Update 2 (minimal repro pinned): `/tmp/kzyield_repro` — `.kz` tor
`t { frame2: *libs/canvas:Frame<frame>, x: i64 }` called from inside a
`! frame f` yield arm. Supplying the phantom `f` as an arg
(`t(frame2: f, x: 1)` or bare-pun `t(f, x: 1)`) -> KORU080 on ALL
params. Omitting the phantom (`t(x: 1)` with `?` optional) -> call
binds (fails later at KORU030 phantom-state in the body, expected).
So: a `*Frame<frame>` phantom value passed as a `.kz`-tor argument
from inside a `!`-yield arm collapses the entire arg binding.
Suspect site: src/ arg-binding for phantom-typed values across the
.kz boundary inside yield-arm scope.

RESOLVED (same session): four-layer fix landed in src/ —
(1) `checkCallSiteArity` skips `impl_of != null` flows (impl bodies are
    declarations; their args=[] marker head is not a call site) — KORU080.
(2) `visitor_emitter` impl-marker-head skip (`impl_of` + args=[] +
    path==event + void return → `const result: @This().Output =
    undefined`, no self-call) — the `~t =` marker was emitting
    `t_event.handler(...)` inside itself = infinite recursion.
(3) `emitArgs` synthesizes `.field = field` for impl self-calls under
    `impl_event_decl` (effect-impl path coverage).
(4) `ast_transform` `implMarkerHead` + `skip_head_thread_fill` — marker
    heads bypass thread-fill — KORU092.
Verified: scalar `.kz` tor runs (`t got 42`); phantom repro
(`/tmp/kzyield_repro/main.k`, `t(frame2: f, x: 1)` in `! frame f` arm)
compiles + runs + BMP. Negative control `t(x: 42)` with frame2 unfilled
correctly refuses KORU092. Repro dirs are /tmp — durable pin pending.

---

### 17. Emission reachability is invisible — Zig-proc→event-handler edges don't count

Same 2026-11-29 report: a translation unit only carries the event structs
*Koru* code references, so a `~proc …|zig` body calling
`module:event.handler(…)` fails `struct '…' has no member named '…'` until
Koru code "warms" each verb. `koru-libs/svg` ships `~pub tor warm`
(svg/index.kz:368) purely to force the canvas decls into the TU — a wart
the file itself documents ("S11a finding"). Every module author with a Zig
escape hatch will rediscover this. Fix direction: emit event decls for
imported modules unconditionally, or have reachability scan `|zig` proc
bodies for `.handler(` references.

### 18. Conventions edges the corpus demonstrates but doesn't name

The same report's discovery-cost table — each item cost ≥1 compile:
chain bindings do not reach into nested arms (use `std/store`); a produce
must be bound (`: _`) or the pipeline refuses it; qualification names are
namespaced (`std/io:allocated!`, not bare `allocated!`); module namespace =
first-path-segment prefix (`libs/canvas` → `koru_libs.koru_canvas` but
`koru/xml` → `koru_koru.koru_xml` — svg/index.kz:13 spells it by hand);
`~` is `.kz`-only. Items 9–13 cover the doc-surface class; the
namespace-derivation rule and the produce-binding rule are the unfilled
cells. Cheapest fix on this whole list: one conventions page.

### 19. PARSE005 redundant-label reports the enclosing record's line, not the label's

Observed twice by the 2026-11-29 consumer: `redundant explicit label 'doc:'`
pointed at the *next* pipeline step's line, sending the search to the wrong
place. The refusal is correct; the span is not — main.zig reports the
record text's `location`, which lands off the offending label when the
record and label sit on different lines. Small diagnostic-precision fix.

### 20. String equality — CORRECTION: `std/string:cmp` exists; residual ask is guard-usable boolean equality

The report lists "no runtime string equality" as the load-bearing gap.
Stale: `std/string:cmp { a, b } | lt | eq | gt` landed ~2026-11-04 (pin
610_025_string_cmp). What the consumer actually needed — equality decidable
inside a `when` guard — is still absent: `cmp` is a three-way branch tor,
and `==` on string-typed operands remains a NEEDS_RULING surface-gap (the
codegen rewrite site carries no type oracle). Design question for Lars,
not a build item: does `when` grow call-conditions, or does a boolean
`std/string:eql`-style tor plus guard support land?

## 21. `: bind` doesn't satisfy branch handling — KORU022 doesn't say so

`call(...): x` on a branched tor binds the `ok` payload but emit still reports
`branch 'ok' must be handled but no continuation found` — the diagnostic can't
distinguish "branch never handled" from "the bind form was used". Every
`get.string` / `env:require` / `dom.at` call site in beji-dispatcher needed
explicit `| ok x` / `| not-found` arms, discovered over ~6 compile cycles.
Fix direction: either `: bind` counts as ok-handling (it demonstrably binds
the payload), or KORU022 names the bind form as insufficient and shows the
arm shape it wants.

## 22. `unknown tor` conflates typo with unexposed surface

`std.fmt:blk` exists in `koru_std/fmt.kz` as `[comptime|transform]` but isn't
callable from `.k` — KORU040 `unknown tor 'std.fmt:blk'` is identical to a
misspelled name. No "declared but not invocable" distinction, no "did you
mean std/fmt:ln". Cost: a probe compile to learn blk is internal-only.
Fix: name resolution should distinguish unresolvable names from names that
resolve to non-invocable decls.

## 23. Emitted-Zig errors: three more unmapped hits (beji-dispatcher)

One session hit all three classes of gap #1 in a single file:
`use of undeclared identifier 'std'` (a `|zig` proc missing
`const std = @import("std")`), `EVP_MAX_MD_SIZE` undeclared (missing `c.`
prefix), and `slice being concatenated must be comptime-known` (`++` over
runtime operands — already pinned red as 520_008). Each required reading
`output_emitted.zig` to map back to the `.k`/`.kz` source. Third consumer
data point (koru-rive, oshun seat, beji-dispatcher) — reinforces #1 as the
top emit-boundary investment.

## 24. `.kz` type positions can't spell `[]const u8` (beji-dispatcher)

Report: inside `.kz` zig helpers, spelling `[]const u8` gets rewritten by
the transform to undeclared `string` — `anytype` works but per the
no-route-around rule that's a koru ruling, not a workaround to keep.
Verified this session: `[]const u8` DOES compile in zig `fn` signatures
and record fields inside `.kz` (websocket/index.kz:77,80;
compiler.materialize-term.kz:9), so the hole is position-specific —
PINNED POSITION (beji-dispatcher, websocket/index.kz): plain zig helper
`fn` signatures inside `.kz` — `fn sslWriteAll(conn, data: []const u8)`
emitted `data: string` → `error: use of undeclared identifier 'string'`
in output_emitted.zig. `anytype` is the in-tree workaround (index.kz:123,184)
but per no-route-around it's a ruling: either the .kz transform leaves
zig annotations alone, or `string` becomes a real emitted zig type alias.
(Note: `[]const u8` in *record fields* compiles fine — index.kz:77 — so
the rewrite is signature-position-specific.)

## 25. Output payloads `[]u8` vs input params `string` — asymmetry (beji-dispatcher)

Verified verbatim: `client.send { payload: string }` takes immutable
string in (websocket/index.kz:344) while receive events yield
`payload: []u8` / `reason: []u8` out (index.kz:368-370). Reported as
consistent with openssl's precedent — i.e. possibly intended, but never
ruled on. Open question for a ruling, not a bug: should output buffers
be `string` (immutable view) or is mutable `[]u8` the deliberate shape?
If deliberate, it wants one line in the surface docs so the next
consumer doesn't file it as a gap.

## 26. `=> err e` yields of obligated record payloads trip KORU030 (beji-dispatcher)

Report: `~client.send.text = client.send(...)` forwarding wrappers hit
KORU030 "Resource 'conn' carries obligation <open!> was not discharged"
at the `=> err e` yield — the err payload is a record `{conn, code, msg}`
and the obligation tracker may not see the conn inside it. Wrappers were
pulled pending ruling: is `=>`-yield of a record containing an obligated
resource supposed to preserve the obligation, or must consumers thread
it explicitly? If it's a tracker gap, this blocks every forwarding tor. Evidence in tree: the
`send.text`/`send.binary` convenience wrappers were pulled pending that
ruling — the intended API survives only as a comment at
websocket/index.kz:24 with no backing tors. KORU030 lives in
auto_discharge_inserter.zig (spent-obligation re-reference). This is
the consequential one of the three: it blocks consumer-facing API
ergonomics, not just spelling. Needs a pinned repro — minimal `.k`
that yields an obligated record through `=> err` and observe whether
KORU030 is a true positive (obligation genuinely dies) or a false one
(tracker loses the yield edge).

**Repro spec (researched 2026-11-29, uncompiled):** base it on
`tests/regression/300_ADVANCED_FEATURES/330_PHANTOM_TYPES/330_013_
auto_discharge_explicit_ok/` — copy the dir, extend its `fs.kz` with a
branched tor yielding a *record* that carries `*File<opened!>` on both
`ok` and `err` arms (the websocket `client.connect` shape: same
obligated resource in every payload record), then call it from
`input.k` with `=>` arms binding the record fields — `| ok { file: f }`
/ `| err { file: f, code: c }` per the dispatch.k `|> => name binding`
shape (beji-dispatcher/dispatch.k:43-94). Open syntax question: how a
`.kz` tor declares a branched record return — `client.connect` carries
no `->` annotation (websocket/index.kz:217), so the branch payloads
likely come from the `~proc` body's yield sites; check a passing
branched-tor `.kz` (e.g. any `| ok {`/`| err {` yield in koru_std
bridge.*.kz) before writing the decl. Verdict wanted: does KORU030
fire on the `=> err` arm only (tracker loses the yield edge — false
positive), or on every arm (obligation genuinely unaccounted — true
positive needing a discharge story through `=>`)?

## 27. KORU031 second instance — `ok` payload type claims the name choke-wide (beji-dispatcher)

`get.int`'s `ok:i64` collided with `client.close`'s `ok:none` inside one
`|>` chain — branch names are claimed choke-wide *by payload type*, so
two producers can't share an arm name with different payloads even when
the reader means different things. Session solved it with a `gwbye`
wrapper tor isolating close's branches — a legitimate restructure
within the ruled semantics (same-name variants must agree payloads,
ast_transform choke-merge rule), not a route-around. Second consumer
confirmation that the rule bites real code; the open item is only
discoverability — KORU031's diagnostic should name the *colliding
payload types* (`ok:i64` vs `ok:none`) and the choke boundary, not just
the duplicate name. Also proven: `*koru/websocket:Client<open!>`
qualified host phantom types spell fine in `.k` decls (the KORU115
form) — belongs in the conventions note (item 18).

## 28. KORU021 — `| arm` attaches by indentation level (beji-dispatcher)

Arms bind to the nearest preceding producer *at their indentation
level* — dedented `| close` / `| err` arms silently attached to
`get.int` instead of `client.recv` until re-indented to `| message m`'s
level. Compiler behaved correctly; the cost is purely discoverability —
item-18 conventions material: "arms attach to the producer whose level
they match; when in doubt, dedent to the intended producer's arm
column." If KORU021's diagnostic doesn't already name the producer it
attached to, that's the cheap fix — the error should say "arm '| close'
attached to get.int (line N), not client.recv".

## 29. Positive proofs from beji-dispatcher (conventions-note cells)

- `std/json:get.int` / `get.string` accept `[]u8` payloads directly —
  the item-25 output-as-`[]u8` shape is workable with std/json as-is.
- `fmt:ln` `:s` specifiers build JSON payloads (Identify frame) — no
  json:emit needed for simple bodies.
- The obligation system forced every error path to close the conn —
  six `gwbye` discharge sites, all compiler-checked. Second consumer
  (after oshun dictate) confirming obligations pay rent on real code.

## 30. Scoped-class on produced values — open design ruling (beji-dispatcher)

`phantom_semantic_checker.zig` (~line 835) rules that a produced value
may not carry the `scoped` phantom class — output positions refuse it
except narrow `-> expr` cases. Consequence observed building
koru-libs/websocket: `client.recv`'s `message.payload` is a borrow into
the conn's `fbuf` — valid until the next `recv`, freed by no discharge —
but the decl can only say `[]u8` (unqualified), so borrow-scoping is a
documented convention (the sse feed-data precedent), not type-enforced.
Design question for koru, NOT a bug: should branch-payload/output
positions grow a scoped spelling (e.g. `[]u8<@scoped>` on yields), or
should escape analysis infer non-retention so neither param-side
`*@scoped` declarations nor output markers are needed? Evidence the
spelling is pervasive not rare: every read-only consumer in koru_std
(`string:new/from-page/append`, `io:print.ln/eprintln/warn`) declares
`string<*@scoped>` because `fmt:ln`/`print.ln` produces are
threadlocal-scoped by design — and the gate judge flags it as unruled
surface. Filed as a ruling item: needs Lars's call on which direction
before consumers keep guessing.

## 31. Segment-tailcall machinery exists but `.k` recursive chains don't reach it

`src/emitter_helpers.zig` carries a full defunctionalized self-call eval
model: self-tail reentry with input-field reassignment (~15513), lane
registers `[fid][live…]` where chained NON-tail self-calls fill a lane and
tailcall the eval segment (~16215-16227), produce/deliver tailcalls
(~16147-16491). Yet plain `.k` recursion crashes: direct self-call
(`count = print.ln |> count(n: n-1)`) and mutual recursion both segfault
at ~1.4M hops / ~30s (repro: /tmp/kztest/rec2.k, rec.k). The path exists;
the shape doesn't qualify — GATE IDENTIFIED 2026-11-29:
`moduleNeedsFlatLaneStack` (emitter_helpers.zig:15944) returns true only
for flows with `impl_of != null`, `impl_variant == null`, passing
`flowIsFlatEligible` — impl-event flows only. Plain `.k` top-level
recursion has `impl_of == null` → lane stack never emitted → recursion
runs on the real Zig stack → ~1.4M-hop segfault. Not a different
backend/IR — same Zig emission, gated on impl-event shape. Feature
item: extend flat-lane eligibility to self-recursive top-level flows,
or document the boundary honestly. Found via beji-dispatcher Phase 2 (Discord gateway loop needs
an infinite iteration mechanism; pump is the fallback).
