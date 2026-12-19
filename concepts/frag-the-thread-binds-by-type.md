---
type: belief
id: frag-the-thread-binds-by-type
provenance: ruled with Lars 2026-07-27 while collapsing koru-libs/curl's async chain; pin 210_176
ts: 2026-07-27
---

# The point-free thread binds by TYPE to the one unfilled parameter — it needs no name and no position (belief)

`frag-pointfree-threads-the-branch-left` settles which branch threads: the sole
survivor, by arity. This settles **where it lands**.

**The rule.** The thread fills the *unfilled* parameter whose type it matches.
Written arguments narrow the field first; then the type decides. Exactly one
candidate binds. Zero or several is a compile error naming them. Pin: 210_176.

Partial fill falls out rather than being added. `send-mail { to, subject, body }`
is three parameters of identical type, and `|> send-mail(to: "a", body: "b")` is
still unambiguous, because two are written. Writing none of several same-typed
parameters is the genuine ambiguity, and that is the error.

**Optional parameters are never candidates**, because an optional is never
*unfilled* — omitting it is already a complete call (`multi.new()` against
`{ allocator: ?std.mem.Allocator }`). This is not an exception carved out; it is
what "unfilled" means. It also supplies, for free, the slot marker that was
rejected as unprincipled: making a parameter optional is a visible way to say
*this is not the thread*, so no `[thread]` annotation is needed.

**A defaulted parameter is never a candidate either, for the same reason** —
the declared default already completes the call. `callSiteMustSupply` exempts
it from KORU080 on exactly that ground; the fill predicate ignored
`field.default` until 2026-12-19, so an ambient same-typed binding could
silently replace a written default (measured: `extra: i64 = 9` filled by an
in-scope `y2`). A corpus census found zero live sites where the fill actually
fired, so closing the slot changed no observable behavior — the code now
matches the semantic the supply-check already stated. Pin: 210_337.

## The belief this repudiates

Implicit argument binding was believed to require a distinguished NAME. The one
shipped instance of it — the implicit expression slot, `expr: Expression`
(110_023/024/025) — has one, and every candidate considered for the thread was a
search for its equivalent: `subject`, `self`, `this`, `it`, and a glyph. The
name was carrying no weight. 110_025 already states the selection is by "the
parameter's TYPE and NAME", and the type alone is what disambiguates, because
`Expression` appears at most once in a transform's signature. So the thread rule
is 110_025 with one condition removed, not a second mechanism beside it.

The related name-based implicit fill described in
`frag-inline-bind-pun-sources` — filling an unfilled field from an in-scope
binding of the same NAME — is superseded for the thread. That mechanism already
had a pinned misfire: 620_006 (KORU038) is a wall built because the binder
`text` punned into a `text: string` parameter while holding a result struct. A
type-matched thread cannot make that mistake; the wall stops being load-bearing.

## Why each candidate failed, so none is relitigated

- **A reserved slot name** collides with domains that already own the word.
  `pcre2:find.all { re: *Regex, subject: []const u8 }` declares `subject` for
  the string being matched — and it is the one parameter that is *not* the
  thread. `send-mail { to, subject, body }` is the same hazard in a second
  domain.
- **`self` / `this`** claim the value is a receiver. Koru has no receivers, no
  methods, no objects; `bump(this: 5)` is a category error. `self` additionally
  means method-receiver throughout the Zig half of every lift.
- **`it`** is the best pronoun of the three and collides with nothing, but it
  would live at the DECLARATION site, where a pronoun reads as a parameter
  nobody bothered to name. It is a use-site word (Kotlin's) in a position that
  only ever reads.
- **A glyph** answers both the collision and the pronoun problem, at the cost of
  the written-out site. Not wrong; simply unnecessary once the type carries it.
- **Binding to the FIRST parameter** — attractive because every threadable
  parameter across curl, raylib, pcre2, vaxis and all 22
  `{ ctx: CompilerContext }` declarations in koru_std already IS first, with no
  convention imposed. Rejected because it would make declaration order
  load-bearing for the first time in the language. 110_025 is the standing wall
  against exactly that, built for the expression slot, with the stated reason
  that position-selection "would silently break any transform that declares
  `expr` anywhere but first". Koru stays order-free.
- **Branch-name matching** (the mechanism the flat `analysis` pass runs on
  today, and the one described in `a-pyramid-is-a-pipeline-hand-unrolled`)
  couples placement to the branch name, which is the volatile side — a branch
  may be renamed freely, a signature may not. It also only ever works when two
  independently-authored modules happen to share vocabulary. `multi.start`
  produces `| started`, `await` takes `p`; there is no name to coincide, and
  naming curl's parameter `started` would be a lie about what it holds.

## What this does NOT touch

Selection is unchanged: the sole unclaimed branch threads, by arity, never
polarity (`frag-pointfree-threads-the-branch-left`). Claiming is unchanged.
Written argument punning is unchanged and stays mandatory — `b(m)` binds by
name, and position means nothing there, which is what 210_094/095/096 wall.

The bright line is **written versus not written**: what you write binds by name,
what you do not write binds by type. Both rules sit on the correct side of it.

## What "type matches" turned out to mean

Identity on the base type, and nothing more. The parser already splits phantom
state off a `-> T` into `return_phantom` and off a parameter into
`Field.phantom`, so the two type strings the desugar compares are *already*
base types — `*Multi<empty!>` finds `m: *Multi<!empty|!open>` with no phantom
logic in the desugar at all, and the phantom-semantic checker then validates
the state exactly as it does for a hand-written argument. Two parameters
differing only in phantom state stay ambiguous, which is right: the thread has
no basis to choose between them.

The question that looked hard — assignability — never arose, because no
coercion is attempted. Numeric widening and `string` versus host slice types
are still unsettled, and they are unsettled in the same way they are everywhere
else in the language, not specially here.

One boundary had to be drawn that the ruling did not anticipate: a
`[transform]`'s input is assembled by the compiler at the call site
(`invocation` / `item` / `program` / `allocator`), so its open parameters are
not slots and it takes no thread. `[comptime]` alone is NOT that boundary —
`frontend { ctx: CompilerContext }` runs at comptime and its `ctx` is an
ordinary author-written parameter.

## The same reading ends the chain

Ruled the same day, and it is one rule applied twice rather than two: **the last
step's `-> T` satisfies the flow's declared `-> T`.** Pin: 210_184.

The asymmetry it closes is the one this belief already names. A branch chain's
terminus vanishes because the last stage's branch NAME matches the flow's
declared branch — `~analysis` ends on its last stage with only a dedented
`| failed` choke, and the compiler self-hosts through that. A bare return had no
name to match on, so it got no such courtesy: the value went nowhere and Zig
said so. Reading the TYPE instead is what makes both ends symmetric, exactly as
it did in the middle of the chain.

Reading the type is also what makes the failures visible, and that is the part
worth keeping: a synthesized terminus that silently dropped a mismatch would
make the flow lie about what it returns. A last step of the wrong type, or one
producing nothing at all, is KORU094 naming both types (210_186, 210_187).

Together with the thread, a `-> T` pipeline now carries no binders at all —
`~frontend` is six stages, one written argument (`ctx` on the head, which
nothing else can supply), and nothing else.

## Open

Unruled, and adjacent rather than downstream: whether `|>` on a void step
becomes illegal in favour of statement listing, and whether naming a value
(`: m`, or destructuring `{ a, b }`) ends the thread. Both were reasoned through
on the same day and neither was ruled.

The terminus rule reaches a LINEAR chain only — every level exactly one unnamed
`|>` step. A bare-return chain carrying a choke arm falls outside it and keeps
the old host leak; whether the terminus should see past a choke the way the
branch desugar does is unruled.

Still name-based, and deliberately left so: the *branch* thread of the shipped
point-free pipeline (`frag-pointfree-threads-the-branch-left`, 210_151/152/153)
picks its slot as the sole unfilled field, whatever its type. The two
mechanisms now sit side by side. Whether the branch thread should also narrow
by type — which would let a stage with several unfilled fields thread where it
cannot today — is unruled and untried.

## The type it matches is the QUALIFIED type — the phantom rides the thread (2026-10-07)

The rule as written was true and the machine that implemented it was reading a
different type. `ast_transform` stores a declared `-> *T<state!>` in two fields
— `return_type` (the base) and `return_phantom` (the obligation) — and the
CONSUME side already knew to splice them back before matching: a param
declared `<!empty|!open>` is re-spliced or the strict rule reads it bare. The
PRODUCE side never got the splice. Three sites handed `typeCanFill` the base
alone:

- `threadProducedBy` returned `return_type` — a `-> *T<state!>` stage threaded
  as bare `*T`;
- `armPayloadType` returned `Field.type` — a `| ok *R<open!>` payload threaded
  as bare `*R` (the payload's phantom lives in `Field.phantom`);
- the `f(): x` return-bind scope entry stored the bare type, so even a NAMED
  binding could not pun-fill a qualified param downstream.

Every one of them met the strict rule honestly — bare `*T` rightly refuses
into `<!open>` — and so the produce side of the language's own headline
feature (`multi.new() |> multi.add() |> multi.start()`, the curl chain that
motivated this belief) was refused by the compiler. Pin 210_319 threads all
three spellings into consume params and runs them.

The asymmetry is the thing worth keeping: a rule enforced on the param side
and dropped on the value side fails in the direction of REFUSING legal code,
which no negative test ever sees — the corpus that caught it was a consumer
(kopium's live agent) doing the ordinary thing. Pins that exercise the
produce side into qualified slots, not only qualified params refusing wrong
args, are the coverage this class needs.

## The candidacy field is the author-written one — the produce is NEAREST (2026-10-13)

"Exactly one candidate binds" was being enforced over a field the subtree fill
had already raided. `punContinuationBinding` ran the scope fill FIRST and the
thread election SECOND, so `other(): o |> produce() |> consume(b: "B")` emitted
`.a = o` — the produce computed and discarded — and
`other(): o |> produce() |> consume()` compiled `.a = o, .b = o` where 210_180
promises KORU093. The refusal was a property of empty scopes, not of the
language.

The reservation doctrine already existed one mechanism over: `own_payload_type`
keeps the fill off slots the arm's own payload is about to take, because a fill
winning by pass order rather than nearness is 690_090's defect shape verbatim.
The `|>` produce thread was the same shape unguarded — `thread != null`
explicitly disabled the guard that exists to serve it. The fix extends the same
reservation symmetrically: every open slot the incoming thread can fill
(`typeCanFill`, the election's own predicate) is skipped by the fill and left
to the election — zero is KORU092, one binds, several is KORU093 naming them.
Pins: 210_320 (the produce is nearest — `a=made`, never `a=other`) and 210_321
(the refusal survives a compatible binding in scope).

What changed in consequence, and it is the semantic content of the ruling: an
auto-filled argument no longer narrows the election. `f(x: T, y: T)` with a
`T` bind in scope now refuses where it used to split `x` to scope and `y` to
the thread — the author writes `x: o` to say which slot the scope value takes.
Written arguments narrow; filled arguments do not. The produce is the nearest
binding of its type in every `|>` step, because "the value that just arrived"
is what `|>` means.

## A produce nobody can reach is a refusal, not a discard (2026-10-13)

The reservation fixed WHO takes the slot; it said nothing about a produce
that arrives where nothing can take it at all. `produce() |> consume(a: "A",
b: "B")` — every slot written — compiled, emitted `const result_1 =
produce()`, and dropped the value where nothing could ever read it. The
checker's own comment ruled it legal: "Complete is never an error." A call
with no unfilled parameters never even looked at the thread — the conveyor
lost its cargo and stayed silent.

An in-election refusal could not carry it: `210_172`'s running-value chain
(`seed(): n |> bump(n) |> bump(n)`) mints its `__thread_pun` holders in the
pun-advance pass, AFTER the election — an election-time refusal condemned a
produce that was about to be named. So the check is a post-pass AUDIT
(`auditDeadThreads`, KORU092: "the {T} produced by '{tor}' has nowhere to
land — every parameter downstream that could take it is already written").
A produce survives unnamed only where it honestly can: at the chain's end,
bound and written (`produce(): s |> consume(a: s)` is landing, not discarding
— 210_323), destructured, or deliberately dropped with `: _`. Union payloads
are eaten by their arms, not offered to the election.

The audit's verdict is stage-relative like the threading it audits: a child
whose callee this stage cannot resolve (a `[with]`-scoped bare name before
resolve-with-scopes) was never offered the thread, so "nowhere to land"
defers to the elaborate segment, where `auditDeadThreadsInProgram` runs after
the names resolve and the verdict is final (641_015 keeps passing; a
`[with]`-scoped dead produce refuses).
