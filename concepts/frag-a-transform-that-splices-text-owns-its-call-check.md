---
type: belief
id: frag-a-transform-that-splices-text-owns-its-call-check
provenance: introduced by the switch(<expr>) scrutinee-prepend commit
ts: 2026-12-02
---

# A transform that splices opaque text into emitted code owns that text's call check (belief)

The purity wall (`checkExpressionPurity` → `textContainsCall`, KORU104)
judges every expression-carrying position it can see — invocation args,
`when` conditions, produce bodies. Two surfaces it cannot see:

- **`Expression`-typed args on non-`template` tors** — the quoting-proc
  exemption in `checkArgPurity` skips them, correctly for procs that
  capture text as inert data and incorrectly for transforms that splice
  the text into live emitted code.
- **Continuation branch names** — `switch()` arm guards are opaque
  strings; they are never AST expressions, so nothing ever parses them.

Measured 2026-12-02: `[bump(y) > 2]` as a `switch()` guard and
`switch(bump(y))` as a scrutinee both passed `-c` clean and died at Zig
emission as `use of undeclared identifier` — a backend error naming a
generated file the author never opened, not a teaching diagnostic.

The ruling: **the transform is the only judge of text it splices.** When
`control.switch` concatenates scrutinee + guard, it runs
`expression_parser.textContainsCall` on the *concatenated* string —
checking the halves separately misses calls manufactured across the
splice (`switch(foo)` + `` `(x) > 0` `` → `foo(x) > 0`), and checking
nothing inherits the incidental refusal-by-name-mangling that was never
a designed wall.

Open question, deliberately not answered here: every other transform tor
with an `Expression` arg (`std/switch:char`, `sort`, `use`, `default`,
`struct`, `push`, `field`) has the same hole. Whether the fix is
per-transform discipline or a narrowed purity exemption
(transform-event invocations lose the quoting exemption) is undecided —
the exemption exists because *some* consumers genuinely want inert text,
and the frontend cannot yet tell quoting procs from splicing transforms.
