---
type: belief
id: frag-a-rewritten-text-drops-its-parse-cache
provenance: ast/parsed-expr-survival leg-2 — stale-retention sweep across ast_transform, template_processor, tap_transformer, keyword_registry
ts: 2026-12-30
---

# A pass that rewrites expression text must null the parse describing the old text, in the same breath (belief)

Expression/condition text and its parsed form — `Arg.parsed_expression`,
`Continuation.condition_expr`, the node-level `condition_expr`s,
`Field.expression` — are two representations of one thing. A pass that mutates
the text without nulling the parse leaves a complete, valid-looking AST node
describing text that no longer exists, and nothing downstream can tell it from
a fresh parse. The stale parse is not partial or corrupt; it is a different,
whole reading of a program the author never wrote — the same failure shape as
[[frag-a-lossy-clone-relocates-meaning]], one level up: there the clone dropped
a field, here the cache outlived its source.

**Why it accumulates silently.** The convention lived as a comment at one site
(the comptime-eval substitution path) while every other mutation site —
thirteen across four passes, including three the audit brief did not list —
rewrote text and kept the cache. Coverage of a pass is not coverage of its
mutation sites; each new rewrite is a fresh opportunity to forget, and the
forgetting is invisible until a consumer reads the cache. The pins that now
guard the fixed sites assert the null directly; they cannot see the next site
someone adds, which is why the convention — not the pins — is the durable
artifact.

**The ruling.** Mutating expression or condition text obligates nulling every
parse cache derived from it, at the mutation site, unconditionally — including
rewrites that provably changed nothing, because "unchanged" is a property of
today's rewriter, not a contract. The one guarded form (null only when the old
text could have carried a parse) is the same rule stated as an invariant, not
a weaker habit.

**What would correct this.** A pipeline that guarantees parse caches are
populated lazily after the last text mutation — then eager nulling is dead
code and the convention inverts to "populate once, at the end." Or a consumer
discovered that genuinely benefits from reading a parse of superseded text,
which would mean the cache was never a cache but a second program.

**Open questions.** (1) `expression_value.text`, `source_value` and
`CapturedExpression` carry expression text with no parse cache — every
consumer today reads at use time, but a future consumer that caches reopens
the class at a new address. (2) The honest guard is convention plus per-pass
pins, same as clone-exhaustiveness — mutation sites cannot be enumerated by a
type, so no wall exists yet.
