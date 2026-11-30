---
type: belief
id: frag-parser-library-peg-on-two-glyphs
provenance: 2026-07-12 design walk with Lars — std/parser research session, sketch in docs/STD_PARSER_SKETCH.md
ts: 2026-07-12
---

# std/parser — PEG decomposes onto the two glyphs; one structural gap (belief)

A complete parser library needs no new grammar formalism: PEG's two structural
combinators are already Koru's two glyphs. **Ordered choice = branch dispatch**
(first matching branch wins — the exact semantics `std/regex:match` ships,
640_001) and **sequence = the chain** (`|>` steps consuming input, binding
results, `->` producing the alternative's value). Terminals are regex pattern
branches unchanged — `std/regex` is the terminal layer, and its own header
already anticipated this (`scan` self-describes as "the terminal layer of the
parser stack"). Repetition dissolves into terminals or rule recursion. The
library invents vocabulary (events), never grammar shape — the same resolution
as the constructor's Redis walk: verbs are events, not a DSL.

**The surface RATIFIED on the 2026-07-12 walk (supersedes this frag's earlier
nested-arm claim, which Lars ruled an invalid AST shape — see the doctrine
below): a grammar is a PROTOCOL, not a DSL.** Rules are effect arms binding a
CURSOR (`! value v`); each rule's body is ORDINARY CODE whose common picker
is the EXPLICIT `std/parser:match(v)` — branches must hang off a thing that
PICKS, never off a binding. The `->` arms of a match are **PATTERNED RETURNS**
(Lars's coinage): the input selects which value the rule produces — the
patterned-branch twin of the effect-resume arm, where the "SOMETHING that
brings the flow to an arm" is the match testing the input instead of a callee
choosing a resume. Sequence is the chain: `sub(<rule>): v` demands a
sub-rule, `lit("...")` consumes a literal (plain text, not regex). Because
the picker is explicit code it is NOT privileged — a rule body may be ANY
code (table dispatch, comptime-loaded data); the comptime codegen is a
PARTIAL EVALUATION of the static match-shape, and a non-static picker is a
loud wall, never a silent misparse. Cut-1 semantics: pure PEG backtracking,
whole-input consumption, furthest-failure line/col errors, comptime
left-recursion rejection. Green: 641_001/002/003.

**Doctrine earned the hard way (the nested-arm mistake): a transform may only
consume shapes the language has RULED, never shapes the parser merely
tolerates.** Cut-1's first sequencing spelling nested bodiless `|` arms under
`|` arms — parseable (flow_parser nests purely by indentation) but senseless:
a `|` continuation off NOTHING. Ruled invalid; the wall + MUST_FAIL pin make
the parser reject it. Effect arms keep exactly one aligned resume level
(210_134 pins flat, 400_133 pins the flow-site use).

**`[with]` RULED (Lars, same walk): scoped vocabulary resolution.** A
`[with]` annotation on a region invocation lets the resolver check the
invoked module for otherwise-UNRESOLVED events in the flow's immediate
lexical subtree — `match(v)`, `sub(value)`, `lit("]")` bare. Unresolved-only
(never shadows), multiple `[with]`s allowed, ambiguity forces an explicit
pick (the keyword-implementation precedent). Boundary doctrine: full
qualification stays the default everywhere; scoped resolution is the region
privilege (dense vocabulary + greppable region head + canon printer renders
qualified). Roadmap-red pin until the resolver feature lands.

**Duplicate-head ordered choice RATIFIED (Lars, 2026-07-17 — the JSON press):
same-named branches with different subtrees are a COMPTIME EXPRESSION TOOL.**
The PEG list idiom (`item "," rest | item`) and the long/short container forms
(`"{" members "}" | "{" "}"`) put two alternatives on one head, and cut-1 has
no epsilon rule to left-factor them away — duplicate heads are essential, not
convenient. The ruling generalizes past the parser: a transform may CONSUME
same-named branches as data, so branch ambiguity is a POST-NORMALIZATION
property. The frontend never judges when-clause exhaustiveness (KORU050/051);
judging happens after transforms, on what they left behind — and the shape
coverage walk stays out of transform-owned (`is_transformed_subtree`) arms
entirely, the same contract as the SHAPE002 skip. Consequence, per
[[frag-diagnostic-stage-follows-pass-home]]: the non-exhaustiveness wall
migrated stages (210_007), and the post-transform first responder learned to
say KORU050's teaching message for handled-only-behind-`when` instead of the
misleading "no continuation found". JSON-full is the instrument that forced
all of this out (641_004 flagship, 641_005 minimal pin) — and it made two
open designs concrete: threading `sub(ws)` between tokens is the loud
verbosity that argues for a trivia/skip declaration, and right-recursive
lists are the shape repetition sugar (`many`/`sep-by`) would collapse.

**Common-head FACTORING in the codegen (2026-07-18, the benchmark press):
consecutive same-head alternatives compile to head-parsed-ONCE + tails
tried in order.** Sound because cut-1 rule functions are DETERMINISTIC —
same position in, same result out — so PEG's backtracking reparse of a
shared head is guaranteed to reproduce the first parse and skipping it is
unobservable. This closed a SILENT EXPONENTIAL: `item sep rest | item`
reparsed every list's last element, compounding 2^depth on right-nested
input (SHOWN: a 111-byte depth-24 right-nested doc parsed at 9 passes/3s
vs 4.0M for its left-nested twin; after factoring both ~5M — the
benchmark repo's json-parse suite carries the cliff gate). The
no-silent-perf-degradation tenet is what made this a defect, not a
curiosity. Factoring does NOT preempt `sep-by`/packrat — deeper overlaps
(same head, diverging mid-chain) still backtrack; it makes the RATIFIED
duplicate-head shapes linear.

**Toolchain gaps the arc surfaced and closed (the instrument working):**
1. The regex engine had NO escape support — no metachar was matchable
   literally in any pattern; std/parser's first terminal (`\[`) found it.
2. KORU100's transform-deferral only covered bindings whose own node invokes
   a transform — data-arms of a transform-ROOT flow (rule names) were flagged
   unused; no corpus flow had that shape until the grammar region.
3. The emitter's inline-body effect bridge synthesized Handlers structs from
   transform-consumed arms and tried to alias wildcard decl branches
   (`const * = Handlers_0.*` — a pattern is not a name).
4. When-clause/coverage checkers still descended into transform-owned
   subtrees (the 2026-07-17 ruling above closed this).
5. SURFACED, NOT CLOSED: the Stage-A string lexer silently DROPS a whole
   statement when a literal contains `\\` immediately followed by `\"`
   (030_018 honest-red pin; suspect lexer.zig indexOfAtDepthZero, whose
   for-loop escape "skip" skips nothing — five hand-rolled in_string
   scanners is the bug class).

Rulings from the walk (Lars, 2026-07-12):
- **`std/parser` lives in koru_std**, not koru-libs — transforms must import
  `src/` engine modules (as regex.kz imports `regex_engine`), and comptime
  transforms cost nothing unused. koru-libs is the C-bindings home.
- **The self-parse wrapper vacates the name**: `koru_std/parser.kz` →
  `std/koru` (`std/koru:parse`, `std/koru:dump`). `parser_generator.kz` (dead
  pre-engine sketch) is deleted by this work.
- **Orthogonality is a design constraint**: std/parser, std/constructor, and
  the type registry are built in isolation, complete alone; composition happens
  only in user flow-space. The parser's tree face is the constructor's
  recipe-as-value arc ([[frag-std-store-design]] adjacent; pin 340_014) — a
  parse pushing recipes into recipes IS the AST, so tree delivery waits on no
  separate recursive-ADT feature.
- **Errors are surface, not afterthought**: `parse-error { line, col, expected,
  found }` from day one; chain-commit-on-consume (no PEG backtracking past a
  committed chain) is the lean because it makes errors precise — an explicit
  semantic trade, open for the walk.
- **North star held loosely**: the metacircular rewrite of Koru's own parser,
  refereed by diffing against `std/koru:parse` + serializer (220_007). An
  instrument, never the destination.

## Interior spans — the node must know its own text (2026-07-25)

Cut-1 shipped a node with `{ tag, text, kids }`, but only `__leaf_` ever set
`text`; `__wrap_` set `tag` and `kids` and left `text` empty. So every interior
node was **spanless**: `render` reconstructed a shape string, `leaf` walked down
to the innermost token, and *nothing* answered "what text did this rule match?"
for a non-terminal. Five of the ten `641_PARSER` pins were red on exactly that,
and one of them — `641_005`, expecting `ok 7,8,9` — was pinning a property the
model had quietly dropped, not a stale spelling. Migrating it to make it green
would have destroyed a real pin.

The fix is small because the span was always in scope: both wrap sites already
had `input[__start..__p]`. `__wrap_` now takes the text, and the parse result
exposes `.text` beside `.render` / `.depth` / `.leaf`.

**Why this is not cosmetic: a parser whose interior nodes have no span cannot
produce location-bearing diagnostics.** It can say which line a *token* was on,
never which line a *construct* was on. That disqualifies it from Koru's own
grammar, where the whole point of the `ERROR_AT` work is that a diagnostic
asserts where it lands. Spans are the precondition for the metacircular north
star above, not a refinement of it.

## Breadth — a rule keeps the parts it names (2026-07-25)

`__wrap_` allocated exactly one kid and `render`/`depth` followed only
`kids[0]`, so the node was a unary chain wearing a tree's vocabulary: nesting
perfect, breadth impossible. It is now a real tree, and **no new surface was
needed to get there** — an alternative's kids are exactly the parts it already
binds: its head plus every `sub(<rule>)` it consumes, in source order. The
grammar already named them; the codegen was throwing them away.

The two produce paths differ, deliberately:
- `-> e` **names** the rule's value, so the node has exactly one kid — whatever
  `e` is. Parts the author did not name are not children. This is what keeps
  the chain-shaped pins (`641_031`) reading exactly as before.
- **No `->`** keeps everything bound, in order. That is where breadth comes
  from: `string s |> lit(":") |> sub(ws): w |> sub(value): v` now delivers
  three children instead of collapsing to one span.

`depth` became `1 + max(kids)` rather than `1 + depth(kids[0])` — with breadth,
"how deep is this tree" can no longer mean "how deep is its first child."
`641_032` pins the whole thing: `pair(3,num(4)) depth=2`.

**The trap worth remembering:** the `alloc` inside the old `__wrap_` looked like
single-kid plumbing and was deleted as such. It was *ownership*. `&.{ a, b }` at
the call site is a stack temporary, so the heap node ended up holding a slice
into a dead frame — every parse silently produced nothing at all, no crash and
no diagnostic, just empty output. A green-compiling generator that emits
use-after-free is the ugliest failure mode this library has; the copy into
heap memory is load-bearing and must survive any future rewrite of `__wrap_`.

## `generate` had no pin at all (2026-07-25)

`~[comptime|command]pub tor generate` — the surface that turns a grammar into a
**standalone parser in another language**, with no Koru runtime on the far side —
had zero coverage in the regression suite. Its only check was
`challenges/backend-bakeoff/run.sh`, a challenge harness outside the board, over
one grammar. The node model was reworked twice in a single session (spans, then
breadth) and nothing in the suite would have caught it if the emitters had
broken, because nothing in the suite ran them.

`641_040_generate_conforms` closes that: it emits the grammar to **both** C and
Zig, builds each with the host toolchain, and checks seven oracle cases covering
values *and* exact error positions (`PARSE-ERROR 1:4 expected ] found end of
input`). Error positions are the part that rots silently — a recognizer that
still says yes/no correctly while drifting on *where* it failed looks healthy
from a distance.

Two mechanics worth keeping, both forced by `tests/regression/.gitignore`
ignoring everything not explicitly negated:
- the oracle is **inline in post.sh**, because a sibling `.tsv` would never
  reach a fresh clone and the pin would quietly stop asserting anything;
- generated parsers are **deleted on success only** — `.gitignore` un-ignores
  `**/*.c`, so a leftover `nums.c` would be committed as though hand-written.
  On failure they stay, which is exactly when they are wanted.

`zig cc` builds the C backend deliberately: zig is already a hard dependency, so
pinning the C emitter costs no new toolchain.

Note the emitters are span-based and do NOT share the `parse` path's node tree —
that is cut-1 by design (a recognizer needs the consumed text, not a shape), not
drift. If `generate` ever grows typed output, it is a second implementation of
the node model and wants the same walls.

## Literal arguments are decoded bytes, not source text (2026-11-30)

`lit("...")` is a compile-time consumer of a string literal. It cannot lean on
the ordinary codegen path, where a Koru string is re-emitted into a target
string literal and escapes resolve downstream: the parser generator is already
measuring the literal's byte length and emitting the byte comparison itself.
If it strips only the quotes, `lit("\n")` denotes the two source bytes
backslash+`n` rather than the newline byte the input string's `\n` denotes.

The rule generalizes past this defect: **any compile-time consumer that
interprets a string literal as bytes must decode the escapes at the
interpretation point**. The decoding here follows the wire-string materializer:
`\n`, `\t`, `\r`, `\0`, quote, apostrophe, and backslash resolve; unknown
escapes pass through as backslash+byte. It is applied consistently in the
`parse|zig` lane and all three `parser:generate` lanes (C, Zig, JS) through the
shared `parser.literal` helper. `641_041` pins the newline case in the normal
parser; the generated lanes were measured against the same grammar. Hex and
unicode escape spellings were outside this measured commission and remain
unmeasured here rather than silently redefined.

## Parse evidence is positions and structure, not projections (2026-11-30)

The July "interior spans" fix gave every node its consumed *text*, but text is
not position evidence: downstream tooling still could not answer which byte
range a construct occupied without scanning the source again, and the public
success arm exposed only the precomputed projections `render`/`depth`/`leaf`/
`text`. That made the typed tree real inside the generated parser yet absent
from user code — a projection of evidence is not the evidence.

The parser's evidence surface is therefore structural: a successful tree node
carries `tag`, `text`, `kids`, and byte `start`/`end`; terminal leaves carry
spans too; and `parse-error` carries the furthest-failure byte `pos` beside
its derived `line`/`col`. The recognizer fast path remains legitimate only
because it is demand-driven: when no consuming arm reads tree evidence the
generator may still emit the flat span parser, but asking for tree evidence
must never weaken strict whole-input parsing or substitute a rescan.

The demand boundary is semantic use, not syntactic position. Because a success
arm is ordinary control flow, tree evidence retains its demand wherever the
whole binding is projected in that arm; `.text` and discarded values remain
non-demands. A span fast path that is correct only for linearly arranged
consumer code is not demand-driven at all — it makes consumer shape semantic,
contradicting the parser's ordinary-code surface.

The standalone `parser:generate` lanes remain span-based recognizers rather
than tree emitters (the cut ruled above), but their error objects must not
drop the byte position either. A generated API that reports only line/column
forces every consumer to reconstruct the compiler's own evidence and is the
same defect one boundary later.
