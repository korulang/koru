---
type: belief
id: frag-a-textual-substitution-over-source-needs-a-code-mask
provenance: 690_267 — a rule arm's row rewrite corrupted a string literal, the second site of the same defect after 230_016
ts: 2026-08-08
---

# A textual substitution over source needs a code/text mask, and having one in the file is not having one at the site (belief)

Koru rewrites source text in several places: the visitor emitter renames
identifiers that collide, the store rewrites `<row>.<column>` into a cell read,
transforms splice rendered bodies. Each is a find-and-replace over a string that
is *mostly* code and *partly* not.

Twice now the same defect has shipped. On 2026-08-07 the visitor emitter
rewrote user identifiers inside string literals, so a message reading
`"a count above zero"` shipped as `"a __koru_event_input.count above zero"` —
compiled, ran, no complaint (230_016). On 2026-08-08 the store's rule-arm
rewrite did the same at a different site: a literal `"e.label is a column"`
became a Zig cell read stored as the row's text, silent on the JS lane and an
unreadable Zig error on the other (690_267).

**The second one is the instructive one, because the mask was already there.**
`entityRefs` computes `ast.expressionMask` at its head. It consulted it in
exactly one branch — the bare identity binding — and not in the
`<bind>.<column>` branch, which is the shape every rule arm uses. So the
protection existed, was paid for, and covered the rare case while the common
case went bare. Reading the function top-to-bottom shows a mask being computed
and looks correct.

So the belief has two halves. The first is ordinary: **any substitution over
source gets a code/text mask, never a special case per known-bad input.** The
second is the one that costs time: **a mechanism being present in a file is not
evidence it is applied at the site that matters.** Grep for the mask and you
find it; grep for the substitution and you find several, and only some consult
it. The check is per-substitution, not per-file.

The subtlety that makes this more than "skip strings": **interpolation inside a
literal IS expression context.** `print.ln("v={{ e.v:d }}")` reads a column
from within a string and must keep working. A mask that skipped literals
wholesale would break every rule arm that prints — and would have looked like
the fix, passed casual inspection, and failed a different set of tests. Both
pins carry that control in the same file as the defect for exactly that reason.

Third site, 2026-09-17, and a new wrinkle: this time the mask WAS consulted
and still shipped the defect. `{{ d.id:d }}` inside a sweep body emitted the
row's `__koru_handle_of` mint into the *format placeholder* — the rewriter
correctly stayed out of the literal and correctly entered the interpolation,
but the mask's model of "expression context" stopped at the placeholder
boundary, while the io transform's contract splits `{{ expr:spec }}` at the
first `:`. The spec tail is a THIRD class — neither literal text nor
expression — so "is this inside `{{ }}`" is not the whole question; inside
one, only the text before the first `:` is an expression (690_122/124/192,
fixed in `expressionMask` itself so all twelve rewriter sites get it). The
belief sharpens: a consulted mask can still be wrong — the mask's model of
context has to match the downstream parser's grammar, not just the
code/string boundary.

Fourth site, 2026-09-23, and the sharpest version yet: `replaceIdentifier` —
the bound-name rewrite behind `__koru_arg_<n>_<u>` mints — consulted the code
mask faithfully (strings and comments untouched, keyword positions handled)
and still corrupted the program, because "code" is not one context. `.name`
in Zig is a MEMBER name — struct-literal label, member access, enum literal —
bound to the left side's namespace, never a reference to the in-scope
identifier. Kopium's `live.k` emitted `p.* = .{ .__koru_arg_m_0 = ... }`
against koru_curl's library-declared `Pending` and the backend compile
refused a field that exists nowhere (230_023). Two compounding subtleties,
both pinned: a naive "skip when preceded by `.`" passes the compile while
shipping the wrong bound value, because `0..m`'s range end IS the reference
(`..` is not member position); and the same corruption inside the body
self-heals — a struct decl in the spliced text flips along with its uses, so
the defect only ever breaks when the type lives outside the rewrite's reach,
which is exactly the library-code case. The belief sharpens a third time: the
mask must model REFERENCE position, not merely code — inside code, "is this
identifier a reference or a name in someone else's namespace" is the next
question down, and `..` keeps it honest.

Fifth site, 2026-10-03, and the inverse of every earlier one: the mask was
consulted, the mask was RIGHT — and the defect still shipped, because the
format placeholder lived where no literal exists. `{{ s.ip:s }}` inside an
unquoted `fmt.blk` block (Source text, not a `"…"` argument) had its `:s`
SPEC rewritten to `__koru_store_Sessions.__koru_handle_of(…)` by
`store.qrewrite`'s bare-binding branch — the emitted Zig format string
became `{__koru_store_Sessions.__koru_handle_of(__koru_sdix_s_L33)}` and
died in Writer.zig, "cannot format slice without a specifier". The site-3
fix taught `expressionMask` the `{{ expr:spec }}` third class, but that
grammar only exists inside literals; in a Source block the mask sees one
uniform expression context and the spec tail has nowhere to hide. The
fix is per-site again — `:`-glued names are spec/qualifier position and a
row handle is never spelled that way — not another widening of the mask:
the mask cannot classify what it cannot delimit. The belief sharpens a
fourth time: **the third class re-forms at every unquoted placeholder
surface; each rewriter that reads bare bindings must refuse `:`-glued
positions itself**, because the mask's grammar ends at the literal edge.

Open: nothing enumerates the substitution sites, and nothing enumerates the
unquoted Source grammars either — `fmt.blk` blocks are the one that shipped
a defect; any other transform that consumes a bare `{…}` body carrying
`{{ }}` placeholders (or a `:` grammar of its own) is the same hole waiting
for its first `s`/`d`/`f`-named binding. The known substitution sites
(visitor_emitter, store's entityRefs, store's bindStrip, qrewrite's refs)
still have no list.

Sixth site, 2026-10-03, and this one revises the fifth's prognosis. Site five
ruled "the fix is per-site again — not another widening of the mask: the mask
cannot classify what it cannot delimit." That was true of the mask AS WRITTEN —
its grammar genuinely ended at the literal edge — but wrong as a bound on what
the mask can own. Teaching `expressionMask` that `{{ }}` inside unquoted Source
text is also an interpolation region made the spec rule fall out for free:
inside `{{ }}`, only the text before the first `:` is expression, and now that
holds whether the `{{ }}` sits in a `"…"` literal or a `fmt.blk` block. The
belief sharpens a fifth time, splitting the rule into its two true halves:
**the mask owns REGION classification** — is this byte literal text, an
interpolation, a spec tail, a char literal, a backtick name — and **the
rewriter owns ROLE classification** — is this identifier a reference or a name
in someone else's namespace. `bind:` (arg/field/label name, 690_362) and
`.bind` (field of another expr, 690_363) are role questions the mask cannot
see; `{{ x:s }}` is a region question the rewriter never should have had to.
A substitution that conflates them gets each wrong at a different site —
the first `:`-adjacency patch answered a region question at the consumer and
was correct everywhere the region grammar already ran, wrong nowhere it
didn't, and silent about why. The adjacency predicate is now one function
(bareBindEnd) instead of an implicit per-site table, which is the first
approximation of the site enumeration this concept has listed as open since
site two.

## Seventh site: the split needs a CHANNEL, not just a split (2026-10)

The sixth-site refinement drew the layering — mask owns REGION, rewriter
owns ROLE — and `bareBindEnd`'s `:`-adjacency then broke `{{ n:d }}` in
query bodies (690_100/271/294 regressed on the board): `bind:` is a name
position in expression context but a VALUE before a spec colon, and the
rewriter's role check could not see the difference because it never
looked at the mask. The layering doctrine now carries its interface:
region classification flows INTO role classification — `bareBindEnd`
takes `expr_ctx` and rules `:` a naming colon only when the mask marks
it expression context. A role rule that re-derives region knowledge
locally is the drift this frag exists to kill; a role rule that CONSULTS
the region map is the intended consumer shape.

## Eighth site: the same defect at the produce-substitution boundary (2026-10-29)

`substituteParamNamesInPlainValue` — the immediate-impl inline path that
splices a `-> <expr>` produce into the caller's `blk:` block — substituted
every identifier matching a param name, and "every" included two name
positions: the record LABEL `{ x: <expr> }` (`x:` names the produced
field — the subflow's own vocabulary, never a reference to the param)
and the member segment `e.x`. A punnable `x` in the caller's scope
(`f(r.x)`) rewrote the label to `r.x: r.x + 1`; the struct-literal
lowerer then read the spliced text as a pun and emitted
`.@"x + 1" = r.x: r.x + 1`, dead at the zig stage (230_032). The defect
was invisible in every test whose produce fields happened not to share a
param's name — the substitution only corrupts when the subflow's field
vocabulary collides with the caller's binding names, which is exactly
the collision pun machinery guarantees will happen (`f(r.x)` puns TO
`x`). The fix is the site-four rule restated at this boundary: name
position is a per-occurrence classification, not a per-string one —
`x` the label and `x` the value sit inside one field entry and split at
the `:`, so the rewriter must consult the character after the match,
not just the match itself.

## Ninth site: the operand's own precedence (2026-12-26)

Same function again — `substituteParamNamesInPlainValue` — third defect
class at this one boundary. Sites four and eight taught the rewriter to
classify the HOST text's positions (member names, record labels); this
one is about the REPLACEMENT: the call-site arg was pasted verbatim into
whatever expression slot the param occupied, so `dbl(n: 3 * n + 1)`
inlined into `-> n * 2` emitted `3 * n + 1 * 2` — 3n+2 where 6n+2 was
owed, measured 17 for n=5 where 32 was owed (230_042). Region, role,
and now OPERAND-ATOMICITY are three separate questions a substitution
must answer; getting the first two right says nothing about the third.
The fix is not a smarter classifier — every landing position past the
label/pun guards is an expression slot, so the operand is parenthesized
unconditionally and `emitValue` sees through the parens. The general
rule this adds: **a substitution that splices fragment-for-identifier
inside a larger expression must make the fragment atomic** — verbatim
text is only safe where the slot already delimits it (a whole-arg emit,
a `const x = <arg>` bind), never where it lands inside an operator
grammar.

## Tenth site: the narrowest mask was the shared one (2026-12-30)

`procBodyScanStep` — the step kernel behind all three proc-body rewrite
passes (`rewriteEffectfulProcBody`, `rewriteReturnsAndStd`,
`rewriteModToBare`) — masked `'…'`/`"…"` literals and `//` comments and
nothing else. A `return`, `std.`, or `$mod.` inside a Zig `\\`
multiline-string line or a `/* */` block comment rewrote as if it were
code; `$mod.` stripped bare inside a host-line string, pinned end-to-end
by 400_258 (pre-fix the token vanished from the printed bytes; post-fix
it survives verbatim).

Two wrinkles this site adds. First, **the shared kernel carried the
narrowest mask of its siblings** — `zigCodeMask` and `extractProcBody`
both already masked `\\` lines; the scan three passes depended on was
the one that hadn't learned them. Consolidation multiplies a mask defect
by its consumer count, and it cuts the other way too: hoisting the kernel
to `codegen_utils` beside `zigCodeMask`/`replaceIdentifier` makes the
region rules single-home, so the next region class is taught once instead
of per-pass.

Second, **"match the siblings" is not a completeness argument — the
siblings disagree.** The migration brief said to match
`zigCodeMask`/`extractProcBody` edge cases; measured this session,
neither masks `/* */` (Zig has no block comments — a fact the brief
itself had wrong). The contract still required `/* */` because the text
being scanned is not always Zig: host bodies carry c-style comments, and
`/*` cannot appear as adjacent tokens in valid Zig, so masking it is safe
for Zig and necessary for the rest. The mask must model the language of
the TEXT BEING SCANNED — a property of the target the body feeds, not of
the file the scanner lives in — and "the reference implementation" is a
floor to check against, never the spec.
