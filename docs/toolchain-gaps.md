# Toolchain Gaps & Friction — consumer-reported

Active intake ledger. Consumer sessions report friction here; each entry
carries its verification level (blocker / not-a-blocker / unmeasured)
and lifecycle status. Items 1–15 (pre-2026-11-29 intake) live in
`docs/toolchain-gaps-archive.md` — numbers kept stable so external
citations ("gaps 21–25") still resolve.

Current items come from the 2026-11-29 consumer wave: the oshun
agent-seat ergonomics report, beji-dispatcher session(s), and direct
session filings. These are friction/gap reports, not rulings — several
may already be known; filing them so they don't get re-derived per
consumer.

## 16. `.kz` tor calls: mixed bare+labeled args can collapse to KORU080 "requires input" for EVERY param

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

## 17. Emission reachability is invisible — Zig-proc→event-handler edges don't count

Same 2026-11-29 report: a translation unit only carries the event structs
*Koru* code references, so a `~proc …|zig` body calling
`module:event.handler(…)` fails `struct '…' has no member named '…'` until
Koru code "warms" each verb. `koru-libs/svg` ships `~pub tor warm`
(svg/index.kz:368) purely to force the canvas decls into the TU — a wart
the file itself documents ("S11a finding"). Every module author with a Zig
escape hatch will rediscover this. Fix direction: emit event decls for
imported modules unconditionally, or have reachability scan `|zig` proc
bodies for `.handler(` references.

## 18. Conventions edges the corpus demonstrates but doesn't name

The same report's discovery-cost table — each item cost ≥1 compile:
chain bindings do not reach into nested arms (use `std/store`); a produce
must be bound (`: _`) or the pipeline refuses it; qualification names are
namespaced (`std/io:allocated!`, not bare `allocated!`); module namespace =
first-path-segment prefix (`libs/canvas` → `koru_libs.koru_canvas` but
`koru/xml` → `koru_koru.koru_xml` — svg/index.kz:13 spells it by hand);
`~` is `.kz`-only. Items 9–13 cover the doc-surface class; the
namespace-derivation rule and the produce-binding rule are the unfilled
cells. Cheapest fix on this whole list: one conventions page.

## 19. PARSE005 redundant-label reports the enclosing record's line, not the label's

Observed twice by the 2026-11-29 consumer: `redundant explicit label 'doc:'`
pointed at the *next* pipeline step's line, sending the search to the wrong
place. The refusal is correct; the span is not — main.zig reports the
record text's `location`, which lands off the offending label when the
record and label sit on different lines. Small diagnostic-precision fix.

**FIXED 2026-11-30 @ 3bfcb7d55** — commissioned herdr gap19-fix (t83),
parent-verified pin 210_336 green. parser.zig gained
Parser.redundantLabelSite (backward source scan for the exact
'name: value' spelling); main.zig gained redundantRecordLabelSite
(newline-counted offset inside record literal text). Pin: label on
line 8, brace on line 10 — pre-fix reported 10:1, post-fix 8:5.
Controls 210_088/089/090/293 green.

## 20. String equality — CORRECTION: `std/string:cmp` exists; residual ask is guard-usable boolean equality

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

**VERDICT 2026-11-30 (commissioned herdr gap24-fix, t84): NOT A
BLOCKER — cannot reproduce on current tree.** `[]const u8` emits
verbatim in .kz zig fn signatures across every tested position
(standalone, real websocket consumer, imported lib module, pub/export
fn, struct methods, tor/branch payloads — the last correctly refused
PARSE003 since those ARE Koru surface positions). No rewrite transform
exists: host_line path writes verbatim, lowerZigType maps Koru string
-> []const u8 (correct direction) and passes []const u8 through.
Likely stale-binary compile when filed — the known failure mode.
Landed positive pin 230_037 (fn byteLen/writeAll !void passthrough)
as regression armor; websocket's anytype workaround can revert to
[]const u8 — verified compiling. Status: not-a-blocker.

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

**VERDICT 2026-11-30 (commissioned devin t7x, /tmp/kztest/gap26/): FALSE
POSITIVE — tracker gap, not semantics gap.** KORU030 fires on EVERY arm
at the `=>` yield for wholesale record passthrough (`| ok o => ok o`,
`| err e => err e`); obligation survives `=>` for bare obligated pointers
and field-rebuilt records — only whole-record passthrough loses it.
Diagnostic itself is precise (names nested field, suggests close); the
verdict is wrong. Wrappers unblock TODAY via destructure+rebuild;
real fix = yield-edge obligation scan looking inside bound record
payloads (auto_discharge_inserter.zig / phantom_semantic_checker.zig).

**FIXED 2026-11-30 @ 4ec354867** — commissioned herdr gap26-fix (t81),
parent-verified pin 330_152 green. phantom_semantic_checker gained
resourceEscapesViaBranchConstructor (single escape decision; pass-through
arm now reads return_branch_fields first); emitter_helpers gained
wholesaleRecordProduceFields repack for the stage-D nominal record
mismatch the pin exposed. Residuals: continuation_codegen.zig:859-917
twin produce path untouched; input_k5 punning bug is a separate item.
Syntax answers: `.kz` branched record returns are `| ok { field: Type }`
decls + `~proc|zig` returning `.{ .ok = .{...} }`; callsite `| err e` +
`e.field` is the real consumer spelling. Next: pin wholesale-yield
MUST_ERROR, then fix the scan. SIDE FINDINGS: 330_013 fixture is RED
(KORU118 'File' capture-kind collision, pre-existing); punning stricter
than documented (PARSE005 on `file: file`/`file: o.file`).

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

**VERDICT 2026-11-30 (commissioned devin t7y): extend-coverage of the
EXISTING loop lowerings — not the flat lanes, not document-the-boundary.**
The flat path is event-handler specialization (defunctionalized
continuation lanes, self-calls only, ≥1 chained non-tail call —
mutual recursion inexpressible by construction). The real mechanism for
tail loops already exists and DOES apply to `.k` flows: self-loop +
mutual-group lowerings emit Zig-level `while(true)` loops
(emitSelfTailReentry ~15591, emitMutualTailReentry ~15613), gated on
isTailForwarder (15470) requiring identity-forwarder continuations
(`| B v => B v` / `: v -> v`). rec2's childless terminal self-call has
conts: [] → not a forwarder → plain recursion → stack death. Compile
evidence: output_emitted.zig has zero __lanes/__koru_cstk/seg_eval —
gate held. Top-level flow fails flat eligibility on shape conditions,
never impl_of per the read. FIX: widen isTailForwarder to accept a
childless terminal self-invocation when return_type is void (soundness
guard — non-void childless call has no result path) — feeds
flowContainsSelfTailForward + continuationIsSelfTailForwarder +
collectTailForwardPaths; bounded emitter_helpers work, loud failure
mode. Mutual .k coverage additionally needs isLowerableMutualMember's
inline_body requirement revisited — second, larger step. std/pump stays
the fallback for genuinely non-tail unbounded recursion. Next: failing
.k pin (void self-tail-call, no `: v -> v`), then widen predicate,
controls 320_121/122/150.

**FIXED 2026-11-30 @ 3d6fd0ed5** — commissioned herdr gap31-fix (t80),
parent-verified. Pin 320_188_void_self_tail_call_loops (20M-hop void
self-call) red pre-fix (crash-139), green post; controls 320_121/122/150
pass. Mutual .k coverage still open (isLowerableMutualMember inline_body
— second, larger step). FOLLOW-UP: effect-then-recurse shape
(print.ln |> count(...)) hits 'unreachable code' on the emitted
return; — see item 33.

## 32. Gate false-positive bypass path — user-ruled direction (2026-11-30)

The deslop/construct gates blocked a verified gap-31 commit on
baseline drift + an undiagnosed p=0.91 flag. User ruling: DO NOT loosen
the checks globally — the trigger-and-look is the value. Instead make
bypassing *when the gate is wrong* cheap and honest: a documented,
visible escape (e.g. a named bypass marker in the commit message the
gate accepts, or a per-commit baseline re-pin with mandatory reason)
that shows up in the log as a deliberate override, not a silent skip.
--no-verify stays the emergency hatch; the goal is a first-class
"gate was wrong, here's why" path that doesn't require hook archaeology.
Status: ruling-needed → now user-ruled; needs a gate work session in
invariants/invariants.kz (:136 deslop, :205 construct-is-a-tor).

## 33. `__koru_self_loop` emits unreachable `return;` for never-completing bodies (beji-dispatcher follow-up)

VERIFIED blocker 2026-11-30 (parent-compiled /tmp/kztest/rec2.k @
3d6fd0ed5+): `count = std/io:print.ln(...) |> count(n: n - 1)` — the
consumer's actual infinite-iteration shape — now reaches the self-loop
lowering but fails stage D: `output_emitted.zig:182:17: error:
unreachable code` — the `return;` gap-31's fix emits inside
`while (true)` is dead when EVERY path hits `continue` (no base case,
no completing arm). 320_188's pin has a completing then-arm so its
return; is reachable; rec2.k has none. The return; must be conditional
on a completing path existing (or positioned where Zig accepts it).
This is THE shape beji-dispatcher Phase 2 needs — infinite iteration
with effects before the tail call. If unfixable quickly, std/pump is
the consumer fallback. Repro: /tmp/kztest/rec2.k (still present).

**FIXED 2026-11-30 @ defa92e18** — commissioned herdr gap33-fix (t82),
parent-verified pin 320_189 green. return; now emitted only when
selfLoopAllPathsContinue finds a completing path — same continuation
tree + same continuationIsSelfTailForwarder predicate detection uses,
so emit/detect can't diverge; conservative on every uncertain shape.
Both close sites fixed (visitor_emitter .k path + emitEventDeclForModule).
Controls 320_121/122/150/188 pass. Residual: mutual-group void members
(emitMutualGroupHandler) use a different lowering — unmeasured.

## 27. `std/json:parse` nested destructure: same-named leaves at different depths collide

`| ok { d: { id: string }, d2: { author: { id: string } } }`-style nested
schemas emit flat `const id` bindings per leaf — two `id`s in one
 Destructure scope = Zig redeclaration error
(`/tmp/kztest/nest.k` repro: `{t, d:{id,channel_id,content,author:{id}}}`).
Depth-aware navigation is the blog's selling point; the binding emitter
isn't depth-aware. Candidate fixes: qualify leaf bindings (`d_id`,
`author_id`) or scope each level's bindings. Found building
discord.k's MESSAGE_CREATE router — needs d.id AND d.author.id.

## 28. `=>` branch yield inside a `! piece`-style effect arm fails emission

`std/string:split`'s `! piece` handler containing `|> => found h`
(propagating an early-exit result out of the iteration) emits
`type 'void' does not support struct initialization` at the arm site
(`/tmp/kztest/lookup.k`, find-handle tor). No regression test shows a
`=>` yield inside an effect arm — possibly unsupported by design
(effect handlers resume, they don't return), possibly an emitter hole.
Either way it blocks the canonical "scan pieces until match" loop —
route lookup, CSV parse, any early-exit iteration. Needs a ruling:
support yield-from-effect-arm, or provide the intended early-exit
spelling (labeled break? found-callback tor?). Found building
beji-dispatcher discord.k route lookup.

## 29. KORU100's suggested fix is itself illegal — the `_` discard contradiction

KORU100 "unused binding" hints "discard the binding using `_` if not
needed", but KORU034 refuses `_`-prefixed binding names outright
("'_' is reserved for digit separators"). The hint teaches a spelling
the parser bans — a doc-vs-compiler defect, not a missing feature.
Either `_name` becomes a legal discard marker (matching the hint and
the checker's own `startsWith("_")` skip list, which already treats
`_`-bindings as intentional discards) or the hint must name the real
discard spelling. Found porting xu-crosslang crc32_iso — every unused
each-binding hits this wall. Arguably the checker code already believes
`_`-names are discards (flow_checker skips them); the lexer disagrees.

## 30. Non-inlined tor bodies cannot see flow-local grids

`std/grid:new(data, ...)` binds `data` inside the creating flow's
emission scope. A `pub tor` whose body reads `data[...]` compiles fine
through frontend+shape checks, then fails backend Zig with
`use of undeclared identifier 'data'` — UNLESS the tor inlines into the
calling flow (tiny tors like sieve's `cnt-of` do; larger capture-chain
tors like crc-pass's do not). The working idiom (listops, sieve):
tors compute values, the FLOW does `std/grid:stored`/reads in produce
position. Worth either documenting as the rule or hoisting grid
declarations to module scope so tor bodies can name them. Found
porting xu-crosslang crc32_iso.

## 31. crc32_iso port: compiles+runs, wrong answer — RESOLVED, was author error

> RESOLVED 2026-12-04: not a compiler bug. The port's `|>` continuations
> (`|> for(0..8)`, `|> std/grid:stored`) sat at the SAME indent as their
> `! each` lines, so they escaped the arm and emitted as sibling loops —
> deterministic wrong checksum, no diagnostic. Deeper indent joins the
> arm; oracle went green (38153323000). The silent-wrong-answer shape
> (escaped continuation compiles clean) is the residual concern — a
> lint for continuation-indent-vs-arm-indent would catch it.

`suites/xu-crosslang/koru/crc32_iso` produces 81345137880 vs oracle
38153323000 (per-pass crc 227710401 vs 2387301145, deterministic across
runs). Verified correct in isolation: bit-step tor (if-expr + `>>`/`&`/`^`
bit ops match python on probe values), capture-write persistence across
nested `for` (63 = 3×(1+20) probe), param-in-for-bound (`for(0..@as(
usize,@intCast(n)))` respects n incl. nested), xor-via-arithmetic
identity, literal vs param bound (identical wrong output — bound
exonerated). Suspects remaining: `data[]` fill correctness (grid:stored
index via capture-field `s.iv`), or `b.crc` capture-field reads inside
the doubly-nested for+tor-call shape seeing stale values. The port is
the repro — narrow by shrinking the pass bound.

## 32. `std/array:sort` is dead surface — template `${expr}` never lowers

`~std/template:define(name: "sort")` interpolates `${expr}` into emitted
Zig verbatim — `error: expected expression, found 'invalid token'`.
`std/array` is the ONLY consumer of `std/template:define`'s
interpolation; nothing in the corpus exercises either, and the library
has zero call sites anywhere (measured 2026-08-02, reconfirmed
2026-12-04 while porting xu-crosslang sort_lcg). Pin
400_188_array_sort_lowers stays RED on purpose — repair
`std/template:define` vs retire both is Lars's ruling. Working sort
path today: pure-.k 2-pass LSD radix (suites/langarena
sort_merge/sort_self shape — lifted verbatim into xu-crosslang
sort_lcg, oracle-green). array.kz header now says DEAD SURFACE at the
top so the next reader doesn't advertise it.

## 33. `for("literal")` cannot sit mid-chain as a `|>` step — PARSE003

`|> for("{\"id\":") ! each ch ...` refuses "unbalanced parentheses in
invocation arguments" (the `\"` escapes inside for-args confuse the
chain parser). `for(range)` mid-chain is fine; `for(string)` only works
as a top-level flow start or as a whole tor body. Workaround proven in
xu-crosslang awfy_json_parser: one `pushlitN{d}` tor per literal
(`name = for("...") ! each ch |> ... | done |> ret0(): _ -> 0`), called
`pushlitN(d: 0): _` — dummy param dodges pin 230_038's empty-param
call bug. Measured 2026-12-04.

## 34. `: r -> r` tail-bind collides with param `r` in emitted Zig

The banked tail-call idiom `tor(...): r -> r` redeclares `r` when the
enclosing tor already has a param named `r` — Zig backend errors
"redeclaration of local constant 'r'" / "shadows local constant". Any
param named `r` (rec/reca/recmid/drv in awfy_json_parser) forces the
bind rename — `: q -> q` works everywhere. Cheap fix candidates:
emitter renames produce-binds per scope, or docs bless `q`.
Measured 2026-12-04.

## 35. ~~`std/store` field-count ceiling~~ — RESOLVED: no defect; sequential `stored{}` semantics was the real bug

RESOLVED 2026-12-04 (seat t102, #35 investigation): the suspected
field-count silent corruption DOES NOT EXIST. Bisect: 16/24/32/40/
48/64-field stores all read back correct sentinels through cross-tor
calls — no threshold, no layout sensitivity. The astar_maze wrong
answer was an author bug: `std/store:stored` multi-field blocks apply
LEFT-TO-RIGHT, so a later field's RHS observes earlier writes in the
same block (verified: `stored{a:1, b:a+10, c:b+100}` -> b=11, c=111).
astar's hpop had `stored{hp_len: hp_len-1, sz: hp_len-1}` — sz read
the ALREADY-decremented hp_len -> off-by-one heap sift -> dead
frontier. Slimming the store coincidentally rewrote hpop with a
local sz and went green. LESSON for ports: never let one stored{}
block's RHS depend on another field written earlier in the same
block — bind via idv locals instead. If sequential semantics is not
the intended contract, that is a separate ruling; today it is
consistent and worth a docs line. Measured this session.

## 36. Bitwise ops exist on u32 only; bit builtins absent on Zig path

CORRECTED 2026-12-05 (seat t102, md5_chain port): `&` `|` `^` `~`
`<<` `>>` `+%` ALL WORK on `u32` values (verified: 240&15=0,
240|15=255, ~240=4294967055, 240<<4=3840). sha256_chain.k already
used them. The ops appear u32-scoped — i64/u64 arithmetic has no
bitwise form (w2/math_bits ports emulated via byte-tables because
their state was i64/u64). The Zig backend still rejects every bit
BUILTIN: `@byteSwap @bitReverse @clz @ctz @rotl @rotr` all fail
KORU040 "unknown tor" (probed 2026-12-05). cs/js `ZIG_BUILTINS` list
`@clz @ctz @popCount @byteSwap @bitReverse` — surface exists
cross-target, never wired to Zig. `@popCount` IS reachable.

Workaround in use (lzw_codec header documents it): `<<n = *pow2(n)`,
`>>8 = @divTrunc(,256)`, `&0xFF = @rem(,256)` — but ONLY for contiguous
low-bit masks on nonneg values. General AND/OR/XOR have no arithmetic
form; byte-table lookup (256x256 grid filled once) is the escape hatch.

Cost: w2_reverse_bytes / w2_rotate_right (Xu `bits.*` workloads,
10M iterations each) need ~100 arithmetic ops/iter emulated — ports
are possible but measure the emulation, not the algorithm. If bit-op
workloads matter, the fix is wiring the existing builtin names into
the Zig-path checker/emitter — the names are already reserved.
Measured this session.

## 37. KORU174 compile-memory budget vs large generated tors

A monolithic tor with ~2000+ chain steps (the 13-round AES-256
decrypt body, ~1.5MB emitted Zig) exceeds the compiler's compile
memory budget — refused at 24GB default AND 40GB raised. Nothing
miscompiled; the frontend just can't hold it. SOLUTION (proven):
split into per-round/per-phase tors (dkinit/dkr1..13/dkfin) —
each tor stays small, total compile fits DEFAULT budget. Rule of
thumb for generated code: one tor per algorithmic phase, never one
tor per whole algorithm at crypto scale. Ledger ask: either raise
the budget ceiling for legit large programs, or emit a teaching
diagnostic naming the split-the-tor fix (current KORU174 message
says raise budget, which didn't help at 40GB).

## 38. Unconditional self-recursion tor → `__koru_self_loop` unused-label backend error

A `pub tor` whose body unconditionally tail-calls itself (no base-case
`if`) emits `__koru_self_loop: while (true)` with no `break`/label use —
Zig refuses: `error: unused while loop label`. The frontend should
reject at analysis time with a teaching diagnostic ("self-recursive
tors need a terminating branch") instead of emitting broken Zig.
Found porting levenshtein_dp: `rnd2` recursed unconditionally;
restructuring to drv-bounded single-shot calls fixed it. Ledger ask:
frontend diagnostic, not a silent backend error.

## 39. Side-effecting calls in recursive `if` then-arm re-execute per unwind

`tor = if(cond) | then |> sideEffect() ... | else |> tor(...): r -> r`
— when the recursion bottoms out, the then-arm's chain steps re-run
once per unwind frame, not once total. Observed: ring_buffer's
`drain+pr` inside drv's then-arm printed the checksum ~800k times
(once per drv frame) instead of once. Workaround (correct): keep
recursive tors pure — accumulate state in grids, run side effects at
top level after the recursion returns. Ledger ask: pin the semantics
(frag) or fix the lowering so then-arm effects run once. Silent
wrong-output class — worst kind; found only because output volume was
obvious. Related to frag-a-midchain-if-step-arm-produce-exits-the-tor
(same if-lowering family, different symptom).

## 40. Variable shift amount rejected — no @shl/@shr path on Zig backend

`x << n` / `x >> n` with a runtime `n` fails backend emission:
`error: LHS of shift must be a fixed-width integer type, or RHS must
be comptime-known` (bloom_filter port, xu-crosslang). The bitwise ops
`& | ^ ~` work on i64, but shift-by-variable has no spelling that
survives to Zig. Every port so far has dodged it: pow2 literal tables
(P2[64] for `1<<b`), comptime shifts only, or arithmetic
mul/div-by-pow2 (chacha20 rotl). Ledger ask: wire `@shl`/`@shr`
builtins (Zig has them; cs/js emitters may already know the surface)
or give shift RHS a legal runtime type. Until then, bit-twiddling
ports carry a pow2-table tax.

## 41. Wrapper-tor produce-discard — fifth occurrence, lint overdue

Pattern: `torA = if(c) | then <chain> | else |> torB(...): _ |> ret0(): _ -> 0`
where torB returns a meaningful value — the discard+literal-0 silently
replaces the recursive/branch result. Hit five times in xu-crosslang
porting: algorithm_search lb/iflb1, treap_ops split+merge+ifmg1 (tree
self-cycle -> infinite cont loop -> 5min hang), avl_tree ins/ifi1/ifi3/
ifi3b (wrong root -> segfault). Every instance compiled clean and only
failed at runtime, often as hangs or silent wrong answers. Ledger ask:
frontend lint — a tor whose body ends `-> <literal>` after discarding a
same-typed call result in tail position is almost always a bug; or a
`-> _` discard marker that warns when the callee's produce type is used
by callers. Worth a frag pinning the idiom: value-returning recursion
must end `: r -> r`, never `: _ -> 0`.

## 42. No lightweight mutable indexed-scalar-array — wordfreq's honest port has no cheap `counts[k] += 1`

Measured 2026-12-05 (wordfreq kernel investigation, osprey board
3.80ms vs cheat-C 1.62ms). Ablation on ReleaseFast builds, ~200 runs:

- no-map variant (RNG + dispatch floor only): ~2.6ms/run
- one-key string-map get/set per token: ~3.7ms (+1.1ms — wyhash +
  StringHashMapUnmanaged probe per get; set rides the 1-entry cache)
- full port (8-way nested-if dispatch on random k): ~4.9ms (+1.2ms —
  branch mispredicts on the k==N chain; any language pays this shape)

The C reference uses `int64_t counts[8]` — a single indexed write, no
hash, no branch chain. Board already labels those cells
`memory-protocol-artifact`; the like-for-like `cmap` C variant
(hand-rolled chained string map) ran ~3.2ms, so the real residual is
~1.4x, not 2.35x. `koru-fold` (telescoped checksum, no table) posts
1.8ms and beats the whole board — the codegen ceiling is proven.

Gap: there is no cheap mutable indexed-array-of-scalars surface.
`std/string-map` is the only mutable map (hash+probe per access);
`std/grid` is declaration-transform machinery sized for tables, not an
O(1) cell write; `std/array` is comptime sort templates. A port that
wants `counts[k] += 1` must either pay hash-map costs or hand-roll.
Ledger ask: a minimal mutable indexed array (grid cell or a
`std/counts`-style surface) so scalar-accumulator kernels can express
the reference's own shape. NOT a codegen defect — emitted handlers are
direct calls and ReleaseFast inlines them; the cost is the data
structure the surface forces.

## 42. `!=`/`==` generic lowering emits a hardcoded `blk:` label — nested inside an if-expr produce's own `blk:` wrapper → Zig "redefinition of label 'blk'" backend failure

Found porting `myers_diff` (xu-crosslang suite): `mk` tor binds three
`idv(v: if(k != d) 1 else 0)`-style produces in one chain. The generic
non-literal `==`/`!=` path in `src/codegen_utils.zig` (~lines 2972,
2986, 3538, 3647) wraps operands in `f(blk: { ... break :blk ... })`
with a HARDCODED `blk` label. When that sits inside an if-expression
produce that is itself wrapped in `blk: { break :blk ... }`, the
nested same-name labels collide — Zig requires label uniqueness per
function. Backend zig rejects with `redefinition of label 'blk'`
(measured: output_emitted.zig:768 vs 767).

Minimal repro NOT yet isolated — `if(k != d) 1 else 0` as an idv arg
with param operands compiles fine (repro_blk3/4 in /tmp); the trigger
in myers_diff's `mk` is narrower (likely the `0 - d` unary-minus
operand or the 6-arg `ifmx` call shape forcing the generic-eq path
inside a produce). Repro file: `/tmp/kx_sha/myers_diff.k` — frontend
passes all 22 passes, fails at backend zig build.

Ledger ask: unique label per emitted block (counter, like
`json.emitcap.kz`'s `blk{d}`) or a non-colliding name for the
eq-lowering block. Same class as gap #38 (emit-shape defects surface
only at backend zig).

## 43. Inline array-literal index `[lit][i]` panics backend — `ArrayLiteralInvalidTarget`

Found porting `bm25_search` (xu-crosslang): `lutinit` stored
`LUT[i] = [0,87,170,...][i]` — indexing a comptime array literal inside a
`std/grid:stored` value position. Frontend passes all 22 passes; backend
emitter panics `attempt to unwrap error: ArrayLiteralInvalidTarget` in
`_emitter_helpers.emitArrayLiteralForField` (via emitArgs→emitInvocation→
emitStep→emitPipelineStep→emitContinuationBody→emitInlineCodeResolvingSplices).
SIGABRT, no diagnostic.

Workaround used: hoist the literal to a top-level `std/grid:stored` block
writing each cell literally. Same dodge-class as the earlier
`[2,4,8,16,32,64][i]` avoidance in slab_allocator's initcs.

Ledger ask: either support literal-index in value position or emit a
proper diagnostic naming the unsupported shape instead of unwrapping.

## 44. `std/grid:stored` block entries read cells written earlier in the SAME block — sees pre-block (stale) value

Found porting `btree_index` (xu-crosslang suite): `prop`'s store block
`{ ACC24=PN[d], ACC25=PI[d], ACC26=NKEY[ACC24], ACC27=ACC26 }` read
`ACC24`/`ACC26` — cells written earlier in the same block — and got the
PRE-BLOCK values. `ACC26` came back as a stale node-count (16) instead of
the fresh `NKEY[p]` (1), so `NKEY[root]` was written 17 instead of 2 and
the root's key/child arrays were never shift-populated — every lookup
descend then hit `CHLD[-1]` → `ISL` bounds panic. Same shape in `isplit`'s
init block (`ACC31=ACC30*32`, `ACC32=ACC30*33` reading `ACC30` same-block)
and in `prop`'s second block (`ACC27=ACC26`).

Rule that emerged the hard way: **a stored block must not read any cell it
writes, directly or transitively** — split into sequential blocks. The
emitter appears to evaluate all RHS against pre-block state (or apply
writes unordered); either way the observable contract is stale-read.

This is the THIRD same-cell hazard variant this campaign (after the
same-index hazard in plb2_sudoku's `sd_update` and the helper-tor scratch
collision in `anode`/`lsplit`) — all three are "cell written and read in
one atomic-looking step sees the old value". The mutual-recursion
produce-drop (gap-class, 2nd instance in btree's bsu/bsl) is a DIFFERENT
mechanism — produce chain vs stored-block ordering.

Ledger ask: either sequential-apply semantics documented + a lint, or
evaluate RHS left-to-right post-write. Minimal repro:
`std/grid:stored { ACC[0].v: 1, ACC[1].v: ACC[0].v }` then read ACC[1] —
expect 1, observe 0 (or stale). Repro file: `/tmp/kx_sha/btree_index.k`
(search `prop` / `isplit` init blocks — fixed by splitting into sequential
stores; oracle 156642/923128089 now exact).

## 45. KORU104 "nested call in produce" misattributes line — real cause was tor declaration order + mid-chain `-> 0`

Found porting `parallel_mapreduce` (xu-crosslang): error pinned
`dtask = std/grid:stored{...}` as a produce-position call violation, but
the identical shape compiled in probes. Actual causes: (a) callees must
textually PRECEDE callers — forward references surface as KORU040
"unknown tor" at backend or misleading KORU104 at an unrelated earlier
line; (b) a `call(): _ -> 0` mid-pipeline terminates the produce expr
and orphans following `|>` steps. Diagnostic cost was real: ~6 compile
cycles bisected what a declaration-order lint would catch instantly.

Ledger ask: (1) frontend should resolve tor refs in a pre-pass so
call-order never matters OR emit KORU040 at the CALL site line;
(2) lint/error for `-> 0` followed by `|>` in one chain.

## 46. Duplicate `__grid_write_L<line>_<hash>_event` when identical `std/grid:stored` blocks share a line attribution — #42 sibling

Found porting `regexp_log_ops` (xu-crosslang): five consecutive
`std/grid:stored { ST[25].v: ST[25].v + 1 }` blocks inside `emitkv` (one per
emitted byte of "KEY=0") all emitted `__grid_write_L416_dfac_event` —
identical content hash AND identical attributed line → zig error
"duplicate struct member name" ×4. The event key is (line, content-hash);
when a tor body's stores are attributed to the tor's definition line
rather than their own, repeated identical stores collide. Same defect
class as #42 (hardcoded `blk:` label → `__koru_eq{d}`): emit-site names
must be unique per occurrence, not per (line,content).

Workaround used: extracted the repeated store into a helper tor
(`emitc`) so only one site exists. Repro: `/tmp/kx_sha/regexp_log_ops.k`
`emitkv` before the emitc extraction; oracle 346800/5826000 now exact.

Ledger ask: same fix shape as #42 — per-occurrence counter in the event
name (`__grid_write_L<line>_<hash>_d<n>`) or content-position disambiguation.

## 47. KORU174 compile-mem ceiling: ~133K `std/grid:stored` cell-writes exceed even 64GB — compile-time scalability wall

Found porting `regexp_search_cap` (xu-crosslang): embedding a 133,419-byte
text as per-cell `std/grid:stored` entries (~8,400 store statements, ~133K
assignment nodes) exceeds the compile memory budget at BOTH the 24GB default
and an explicit `KORU_COMPILE_MEM_MB=65536`. Nothing miscompiled — the
compiler refused cleanly — but the ceiling means large literal data cannot
be embedded; programs must generate it at runtime. For scale: log_ops's
~3K cells compile fine; 133K does not. The wall is somewhere between —
unmeasured exactly.

This is a SCALABILITY gap, not correctness: emitted code would be fine.
Ledger ask: (a) measure the actual ceiling (bisection on store count);
(b) consider a bulk-literal surface (`std/grid:stored` range/blob form, or
comptime string→grid lowering) so large static data doesn't pay per-cell
AST cost; (c) at minimum document the ceiling where users will hit it.

Repro: `/tmp/kx_sha/regexp_search_cap.k` (pre-builder version, 2.78MB,
TB stores block) — fails KORU174 at 64GB; `/tmp/kx_sha/searchcap_NOTES.md`
has the full context.

## 48. `nested_result_N` scope leak: grid-write event result referenced across sibling union arms

Found porting `file_roundtrip` (xu-crosslang): a tor whose body is
`string:cmp(...) | eq |> std/grid:stored{...} |> ret0 | lt |> failp | gt |> failp`
emits Zig where the `.lt`/`.gt` arms reference `nested_result_0` — a const
declared INSIDE the `.eq` arm's scope (the grid-write event handler result).
Sibling union arms must not see each other's temporaries. Error:
`use of undeclared identifier 'nested_result_0'` at Stage D.

Repro: `/tmp/kx_sha/file_roundtrip.k` `chk` tor BEFORE the sum-as-param
restructure (v3) — union arm containing `std/grid:stored` + sibling arms.
Port workaround used: thread sum as i64 param, no grid write inside union
arms (also cleaner). Minimal repro shape: any `call() | armA |> grid:stored{}
| armB |> other` where armB emits a reference to armA's event result.

Ledger ask: reset nested_result bindings per union arm at emit, or scope
the const declaration to its arm block.
