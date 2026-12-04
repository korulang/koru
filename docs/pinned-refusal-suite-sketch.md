# Pinned refusal + suite manifest — design sketch

Commissioned 2026-12-03 (arbiter t102). Status: **sketch, not code**.
Question it answers: which bespoke regression-suite mechanisms deserve to
be first-class Koru surface, and what would that surface be?

## The claim being made first-class

> A negative test must name its diagnostic identity.

Today this lives in bash: `MUST_ERROR` + `EXPECT CONTAINS error[KORU104]`
+ `ERROR_AT 12:5` + `expected_error.txt`, spread across four files, enforced
by `regression_lib.sh` guards (`no-error-pin`, `config-error`). The suite
already *refuses* unpinned negatives — the policy is real, it's just
expressed as grep over marker files.

## What exists today (the map this builds on)

| Layer | Surface |
|---|---|
| In-language unit tests | `~[keyword|comptime|transform] pub tor test { expr: Expression, source: Source, ... }` in `koru_std/testing.kz` — generates Zig test blocks, `validate-mocks` refuses unmocked impure tors. Siblings: `test.with-harness`, `test.harness`, `test.property.equivalent`, `assert`/`assert.eq`/`assert.contains`. |
| Compiler conformance suite | `tests/regression/<cat>/<test>/` dir-per-test; `input.k`/`.kz`, `MUST_RUN`, `MUST_ERROR`, `EXPECT` DSL (`CONTAINS`, `NOT_CONTAINS`, `STDOUT_CONTAINS:`, `ERROR_AT`, `FRONTEND_COMPILE_ERROR`, `BACKEND_COMPILE_ERROR`), `expected.txt`/`_patterns`/`_error`, `post.sh`. |
| Diagnostic identity | `ErrorCode` enum (u16) in `src/errors.zig`; transforms refuse via `ast.refuse(alloc, reporter, .KORU161, loc, module, fmt, args)`; diagnostics render `error[KORU###]`. |

## The hard constraint that shapes everything

A refusal test's subject is a program that **does not compile**. It cannot
be `source: Source` — live code inside a compiling file would fail the host
compile before the test means anything. The subject must be **data**: text
or a path, fed to a nested compile.

This is why `test.refuses` cannot be a variant of `test(...) { ... }` —
that tor's `source:` block is spliced into the host program. Refusal tests
live one level up: they are *suite* declarations, not program declarations.

## Proposed surface

### 1. `test.refuses` — the pinned negative, first-class

```koru
// in a suite file (see §2), or standalone in a .kz
suite.refuses("320_192 guard call refused") {
    program: "pub tor f { y: i64 } -> i64\nf = switch()\n| [bump(y) > 2] -> 1\n| default -> 0",
    with: "error[KORU104]",
    at: "4:5"          // optional — the ERROR_AT dimension
}
```

Semantics: at compile time of the suite file, a transform takes `program`
(text), runs it through the frontend (parse → check → lower far enough to
surface diagnostics), and asserts:

- compilation **fails** (a program that compiles is a failed test — same
  as today's `must-error-passed`),
- the diagnostic stream contains `with` (literal substring today; typed
  code later — see §4),
- if `at` is present, some diagnostic's `-->` location matches (the
  `ERROR_AT` rule).

**Why this is the payoff**: the pin is checked *by the compiler, at compile
time of the suite file* — not by bash after the fact. Vacuity becomes a
compile error. The suite stops being a script that inspects the compiler
and becomes a program the compiler checks.

Load-bearing assumption to verify first: a `~[comptime|transform]` proc
can invoke the frontend pipeline on a `string` program — parse to AST,
run the checker, collect `ErrorReporter` diagnostics — without a full
`koruc` subprocess. `testing.kz`'s `test` transform already imports
`parser`/`ast`/`emitter_helpers` and receives `program`/`allocator`, so
the pieces are in scope; whether "check-only, no emit" is reachable is the
one thing to spike before committing to the spelling.

### 2. Suite manifest as data — the suite declares itself

Today the suite is *discovered*: `find tests/regression -name input.k*`.
Proposal: a manifest file per suite root — `suite.kz` or `koru.suite` —
listing entries as data:

```koru
suite "regression" {
    covers: "tests/regression"
    refuses("...") { program: ..., with: ... }
    runs("320_191 ...") { input: "tests/.../input.k", expects: "..." }
}
```

A `~[comptime]` transform over the manifest performs **the config-validation
phase in Koru**: contradictory declarations, unpinned refusals, missing
input files, expectation-without-marker — today's `config-error` /
`no-error-pin` guards, but as a compile-time lint of the suite definition
itself. "The harness refuses malformed claims" becomes "the suite file
doesn't compile."

Migration bridge (the honest path, not a flag-day):

1. Manifest v0 is **generated from existing dirs** — a transform walks
   `tests/regression/`, reads markers, emits `suite.kz`. Zero behavior
   change; the bash harness keeps running.
2. `run_regression.sh` learns to read the manifest for discovery/filtering
   while still executing tests the old way. The manifest becomes the
   suite's *declared* shape; the dirs remain the *executable* artifacts.
3. New tests can be authored manifest-first; old dirs convert lazily.

### 3. What stays harness — deliberately

Execution, timeout+retry, parallelism, backend-closure cache, artifact
hygiene, board snapshots, `post.sh` (until §4 lands). These are instrument
concerns; promoting them would be cargo-culting plumbing. The line: **the
manifest declares what a test *is*; the harness decides how it *runs*.**

## The diagnostic pin: string now, typed later

`with: "error[KORU104]"` matches today's `EXPECT CONTAINS` exactly — honest,
zero new machinery. The typed upgrade is exposing `ErrorCode` to Koru:
today `.KORU161` is a Zig enum literal reachable only inside `|zig` procs.
A `std/errors:code("KORU104")` or enum mirror would let `with:` take a
compile-time-checked reference — a typo'd code becomes a suite compile
error instead of a silently-unmatchable string. Worth doing, but it is a
compiler feature of its own; string-pin v1 does not block on it.

`at:` (location) rides the same upgrade path: today `ERROR_AT` greps
`-->` lines; first-class keeps the same semantics, typed when the
reporter's location type is exposed.

## Relationship to existing `test(...)`

No collision — they occupy different layers:

- `test(name) { ... }` → positive **unit** test inside a program; emits a
  Zig `test` block; subject is live code.
- `suite.refuses(...) { program: ... }` → negative **conformance** test;
  subject is text; asserted at suite-compile time, not runtime.

`test.property.equivalent` is the precedent for the shape: a `~[comptime|
transform]` tor taking `source:` and doing compile-time analysis. The
refusal tor is its negative sibling.

## Open questions — Lars calls

1. **Where does `suite.refuses` live** — `koru_std/testing.kz` (extends
   the existing test family) or a new `std/suite` module (suite is a
   different layer than unit testing)? Sketch leans `std/suite`: the
   subject-is-data constraint already separates them.
2. **Does the manifest replace dir-markers or sit beside them** — sketch
   assumes beside-then-absorb; replacing `MUST_RUN`/`expected.txt` outright
   is a bigger ruling.
3. **Typed `ErrorCode` exposure** — its own commission; string-pin is the
   v1.
4. **Scope of v1** — `suite.refuses` alone (the pinned negative) is
   independently landable; the manifest lint is the larger second half.
   Recommend splitting the commission.

## Verification plan (when this becomes code)

- ~~Spike first~~ — **done, see Spike results below.**
- Pin: port `320_192`/`320_193` (this week's call-refusal tests) as the
  first `suite.refuses` entries — real subjects, real codes.
- Manifest v0 generator: walk `tests/regression/`, emit `suite.kz`, diff
  against marker-derived expectations — the generator is itself checked
  by "does the bash suite still agree."

## Spike results (2026-12-04, arbiter t102 legs)

The load-bearing assumption is **proven in final form**. A `|zig` proc
inside a `.kz` file can frontend-check a string program and collect
`ErrorReporter` diagnostics end-to-end — but only on the **transform**
surface, not comptime.

**What was measured** (spike files `/tmp/koru-spike/spike{,2,3}.kz`):

| Surface | Result |
|---|---|
| `~[comptime]` proc, import-free subject | ✅ `Parser.init` → `parse()` → `FlowChecker.checkSourceFile(.frontend)` → `reporter.errors.items` — `error[KORU104]` with `--> file:line:col` + hint. Runs inside `backend_output`'s `comptime_main` during the Zig build. |
| `~[comptime]` proc, import-bearing subject | ❌ **Zig comptime cannot do file I/O** — `ModuleResolver` can't read `std/io` off disk; check silently returns zero diagnostics. Ceiling, not a bug. |
| `~[keyword\|comptime\|transform]` proc (the `test`/`switch` shape) | ✅ **Full pipeline on the real `320_131` input** (`import std/io` + for-bound call): `Config.default` → `ModuleResolver.init(koru_home override)` → `Parser.init` → `parse()` → `checkSourceFile` → result file reads `hasErrors=true count=1 first=KORU104 at 7:1`. Runs inside the backend exe at **runtime** — real I/O. |

**Mechanics that matter for the design:**

- Transform proc bodies compile into the `backend_output` module — the
  same curated ~39-module `addImport` surface as comptime procs
  (`koru_std/build.zig:586-629`). `module_resolver`/`config` are absent;
  **the fix is +2 `addImport` lines** there (modules already exist in the
  graph, transitive deps wired, zig lazy-analysis ≈ free for programs
  that don't use them). Verified by patching the *generated* `build.zig`;
  the template edit is ready to land — suite `440_056` has since cleared.
- Diagnostics extract as **typed values**: `reporter.errors.items[i].code`
  is the `ErrorCode` enum (`@tagName` → `"KORU104"`), `.location.line` /
  `.column` give the `ERROR_AT` dimension — no string-grepping needed.
- `checkSourceFile` signals failure as a Zig error *and* fills the
  reporter — catch, don't propagate. Catastrophic parse failures return
  `error.ParseError` — a different class than collected diagnostics.
- Exfiltration: `std.debug.print` is suppressed through `zig build`;
  `@compileError` probes work at comptime; at backend runtime, plain file
  writes work (used for the result capture).
- `file_name` extension selects `.k` vs `.kz` dialect; `test-generation`
  in `compiler.kz` documents the `parser.is_k` fix for `.k` subjects.

**In-tree precedents found** (the feature is closer than the sketch
assumed):

- `~pub tor parse { source: string, module_name: string }` in
  `koru_std/compiler.kz` — "Parser service … dynamic module loading
  during compilation passes" (parse→items; no flow check).
- `test-generation`'s inline `Parser.init`+`parse()` with the `is_k`
  dialect fix — the exact pattern `suite.refuses` needs, minus the check.
- `cell.kz` transform signature carries `reporter: *std/compiler:ErrorReporter`
  — an **ambient reporter handle exists** in the transform protocol;
  `suite.refuses` may not need its own reporter at all.

**Design consequence**: `suite.refuses` is a `[transform]` tor (like
`test`/`switch`), not a comptime proc — the sketch's original guess is
confirmed, and option (a) from the boundary discussion collapses to the
+2-line `build.zig` edge, which is required regardless of surface.
