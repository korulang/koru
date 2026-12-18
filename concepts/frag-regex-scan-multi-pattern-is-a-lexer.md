---
type: belief
id: frag-regex-scan-multi-pattern-is-a-lexer
provenance: 2026-11-30 regex multipattern scan implementation for the Aburo parser-red upstream gap
ts: 2026-11-30
---

# Multi-pattern regex scan is lexer disambiguation, not ordered-choice matching

`std/regex:scan` is the streaming terminal layer: every pattern branch competes
for the next occurrence in the input. The first ruling is **leftmost across
patterns** — the earliest start wins. When several patterns start at the same
byte, the scan is a lexer, not PEG ordered choice: the longest span wins, and
branch order resolves only an exact same-length tie. That is the keyword versus
identifier rule: exact keywords can outrank identifiers by branch order, while a
longer identifier still wins as one token.

This is deliberately different from `std/regex:match`, whose branches are
ordered full-input alternatives. Scan branches are not alternatives tried at one
position for the whole subject; they are token patterns competing over a stream.
Applying match's first-branch rule at a shared start would split maximal tokens
(`fnx` into `fn` plus `x`) and make the scan unfit as the parser stack's lexer.

Single-pattern scan is unchanged: each pattern still uses the engine's
leftmost-longest unanchored search, matches are non-overlapping, and an empty
match advances one byte. Multi-pattern dispatch only chooses which pattern owns
each span before that pattern's ordinary payload/capture delivery runs.
