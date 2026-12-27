---
type: belief
id: frag-an-arrays-edge-bytes-do-not-name-its-production
provenance: koru-arrayliteral-panic brief — koru-rive's data_viz_demo audit SIGABRT'd on `[_]f64{...}[k]` args; the first/last-byte classifier was the defect
ts: 2026-12-27
tags: [koru, emitter, literals, classification, text-shape]
---

# A bracketed value's edge bytes do not name its production (belief)

The Zig emitter classified "is this arg value an array literal" by reading
two bytes: `trimmed[0] == '[' and trimmed[len-1] == ']'`. Ten call sites
carried the same predicate — invocation args, subflow continuations,
branch constructors, field puns, struct/array literal elements, adaptive
deref, produce values — and every one inherited the same unstated belief:
**the outermost characters of a bracketed value identify which grammar
production it is.**

They do not. `[_]f64{ ... }[0]` opens with `[` and closes with `]` and is
not a comma-list literal — it is a typed array literal carrying an index
suffix, an expression. `[a, b][0]` wears the same edges. The predicate
cannot separate a literal from an expression that merely touches brackets
at both ends, because bracketed *syntax* is shared across productions:
index suffixes, typed-literal heads, and slice types all use the same
delimiters. Edge bytes are necessary for the literal shape and never
sufficient.

The failure was loud only by accident. `emitArrayLiteralForField`
received `[_]f64{1.0, 2.0}[0]`, sliced `trimmed[1..len-1]` as element
text, and read `_]f64{1.0, 2.0}[0` — no top-level comma — as a single
element on a non-slice `f64` param, hit the `ArrayLiteralInvalidTarget`
refusal, and the emission boundary's `catch unreachable` turned the
refusal into SIGABRT — the
[[frag-a-catch-unreachable-asserts-the-callees-whole-future-error-set]]
defect shape firing at a second site. koru-rive's perf audit measured
the reach: data_viz_demo binds `[_]f64{...}[k]` matrix cells to `a: f64`
params throughout.

The corrected predicate is structural: trim, require the brackets, then
scan with bracket depth (quote-aware) and accept only when depth returns
to zero exactly at the final byte — the outermost pair must enclose the
whole value, which is what makes the interior a comma-separated element
list. A live suffix after the close (`[i]`, `.field`) fails the scan and
takes the expression path.

Two lessons the fix encoded:

1. **A classification predicate over emitted text must verify the
   production's structure, not its delimiters.** First/last-byte checks
   are the shallow version of every shape test, and they pass exactly on
   the inputs where two productions share surface syntax — which is where
   the interesting inputs live.
2. **Correct routing does not imply correct spelling.** Once
   `[_]T{...}[i]` reached the expression path it emitted verbatim, and
   `const a = [_]i32{1, 2, 3}[0];` is not valid Zig — the literal needs
   parentheses before the suffix: `([_]i32{1, 2, 3})[0]`. The classifier
   fix decided the value was an expression; making the expression
   spellable was a second, separate defect the reroute exposed rather
   than caused.

Adjacent, unmeasured: `ifConvPlainValueShape` keeps an edge-byte bracket
check but in the conservative direction (over-excludes bracketed values
from if-conversion), so it cannot misroute — only leave optimization on
the table. The JS/CS emitters carry no array-literal arg classifier at
all; nothing to twin.
