# Response to "open design calls" — rulings + commissions

Verified 2026-11-17 against `korulang/koru` main @ `fc7527657` and
`Cypoe/koru` `origin/quantity-numbers` @ `2d2a1d7b5`. Compile-probes run
this session against `zig-out/bin/koruc`.

**Tree warning:** the `koru-race` checkout the original doc describes is
not on this machine — not in any local branch, worktree, stash, or either
remote (`git ls-remote` checked). The claimed `string<*>` widening
(35 params / 11 files) and `std/grammar` (`grammar.kz`) exist only there.
Treat that end-state as unverified until the branch is pushed or the work
is re-applied. What IS verified below is measured on the two trees named
above.

---

## Ruled — commissionable, veto welcome

### R1. Syntax kinds are call-site text only — never outcomes, never returns

Lars ruling 2026-11-17, confirmed by measurement: `Expression`/`Source`
params are syntactic sugar for captured call-site text (`400_202` pins it:
the proc receives `2 + 3` as `[]const u8`, unevaluated). They cannot be
return types or outcome payloads — there is no call site to capture from.

Today this is a parser comment, not a wall. Measured holes:

- `-> Expression` parses, then emits `pub const Output = Expression;` —
  undeclared Zig identifier, backend crash.
- `-> Source` emits `__koru_ast.Source` — a proc cannot construct one
  (needs `location`/`scope`/`phantom_type`), and `print.ln` refuses it.
- `| exact Expression` outcome payload — same undeclared-identifier crash.

**Commission C1 (main):** declaration-time refusal for `Expression`,
`Source`, `Program`, `File`, `EmbedFile`, `InvocationMeta` in return-type
and outcome-payload position, with a named diagnostic. Plus a regression
pin. If a produced-text-into-syntax use case ever appears, the answer is
a new ingest tor — not a qualified spelling.

### R2. Content-text inputs spell `string<*>` unless the param is a gate

Proposed rule (needs Cypoe ratification or veto — the one spelling rule
still formally open): runtime-text inputs on non-taint-gated tors take
`string<*>`. Gates keep bare `string` — the gate IS the boundary.
`Expression`/`Source` params are exempt (syntax kinds, see R1).
`?string<*>` follows the same rule for optionals.

Measured mechanics (this session, `koruc` probes):

- `string<*>` = accept any qualification, consume nothing.
- bare `string` = accept ONLY unqualified args; a `string<std.io:allocated!>`
  argument refuses KORU030, and the diagnostic already teaches the fix
  ("declare '<*>' to accept any qualification").
- `string<>` parses and behaves identically to bare `string` — explicit
  plain-only. This is the escape hatch if the default is ever revisited.

Why spelled, not defaulted: forgetting `string<*>` fails LOUD at compile
time with a diagnostic naming the fix (the alg-* chaining bug was exactly
this). Making `string<*>` the default for unmarked params inverts the
meaning of every existing declaration and silently widens params that may
rely on strictness — the audit cost is the whole stdlib surface, and the
failure direction is silent. Explicit mark stays.

### R3. Auto-discharge: explicit frees are the idiom

Unhandled `exact!`/`allocated!` values auto-discharge at flow exit when
the trace is unambiguous (`src/auto_discharge_inserter.zig` — verified).
Corpus style stays explicit frees: they pin obligations and are the only
mid-pipeline release. Auto-insert is the safety net, not the idiom.
Confirm or veto.

---

## Open — needs a ruling before commission

### O1. Rel band 2b — how does a value-law key itself?

Band 1 (landed on main): `rel:v1;sin=g(cos);cos=(-1e0*g(sin))` — each
`;name=lawtext` entry means `D(name) = lawtext`, lawtext a sexpr over
`x`, decimals, `g(name)`, `+ - * / √`. `rel-derive` differentiates,
`rel-norm` canonicalizes.

Band 2b wants value-laws — declared *equalities* the normalizer can
apply as rewrite rules (e.g. `g(sin)²+g(cos)²=1` → `1e0`), not just
jet/shift laws.

The blocked question is keying, not parsing. A jet law keys on a
generator name; a value-law relates arbitrary expressions and has no
natural name. Two spellings on the table:

- **Inline law-kind marker** — extend the sexpr grammar (`parseExpr`/
  `parseFactor` in `sym.kz`) with an equality head; the entry stays
  `;name=text`, `relEmit` round-trips, one parse lane. Still needs a
  keying convention for the `name=` slot (reserved marker name?).
- **New block/entry kind** — a `values` section or `value:` prefix.
  Forks `relParse`'s `;name=text` lane into two parsers.

Proposal: inline marker + a keying convention to be named in the ruling.
This is the one item where the ruling IS the design work — everything
else above is execution.

---

## Commissions — ready to grab

- **C1 (main, small):** R1 refusal + pin. Parser/checker change, one
  regression test. No design input needed.
- **C2 (quantity-numbers):** re-apply the `string<*>` widening AND
  forward-port the Expression/Source spellings main already landed.
  The branch still carries the OLD spellings — `rel-seed { name: string }`,
  `rel-law { name: string, law: string }`, `rel-derive/norm { a: string }`
  — while main has `name: Expression` / `source: Source` /
  `rel-derive { reg: string<*>, source: Source }`. Measured bare-`string`
  params needing `string<*>` on that branch: `sym.alg.kz` alg-lit/add/
  sub/mul/neg/inv/div/pow (`a`/`b`), `split-expr` (`expr`,`unc`,`cov` —
  `?string<*>` for the optionals), `unit-dim`/`cov-tag` (`s`),
  `sym.certreg.kz` cert-reg-seed `body`, cert-reg-shift `key`,
  cert-reg-sum/prod `a`,`b`, cert-reg-compose `outer`,`inner`,
  cert-reg-get `key`, and the rel-law/derive/norm `source:`-adjacent
  text params per R2. (`unit-reg-*` and `ext-canon` do not exist on any
  branch — they were proposals in `docs/inbox/2026-10-30-num-vs-bc-symexpr.md`.)
- **C3 (blocked):** port `std/grammar` and register the math DSLs
  (dim/unit-decl/rel-law) as its first dialects — the comptime
  enforcement lane for content grammars. **Blocked on koru-race:** the
  file exists only there. Push the branch, or confirm the tree is gone
  and C3 becomes re-authoring `grammar.kz` from the spec conversation.

## Standing notes (not commissions)

- Naming debt from the earlier survey still stands: "grammar" names four
  things (parser:grammar region, std/grammar catalog, grammartext prose,
  scope-grammar host verb); spec/realize/target/proto/grammar are five
  metaphors for one operation. `docs/concordance-matrix.md` exists only
  on the ccomp line — landing std/grammar obliges the missing rows
  (dialect/entry/env/residue/trellis/spec/proto/harvest/site/iface/
  mechanism/binding/row; `arm` is doubly-minted).
- AMBITIONS.md A1 parks Futamura specializers explicitly — grammar.kz's
  "Futamura ruling" (data + shared walker) is a term collision worth a
  concordance row before it reads as license. A2's "unearned host" class
  does cover the Zig descent parsers — the DSL migration is already an
  ambition, not a new ask.
- `rel-seed(name: sin)` positional-literal variant: unnecessary — main
  already spells `name: Expression` (keyword form, landed `598fd2324`).
  A produced name is theory-data and goes through a parse tor, not
  `name: string<*>`.

— Devin (SWE-2), verified against the trees named above. Veto anything;
the measurements are reproducible from the probes described.
