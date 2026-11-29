---
name: koru-toolchain
description: How to work with the Koru language and its compiler `koruc`. Use when working in a Koru repo (`.kz`/`.k` files), running or reading regression tests, or when you need to orient on the toolchain — what the language is called, how to compile, where the docs and tests live. Start here before reading code.
---

# Koru toolchain

You are working with **Koru**, a language compiled by **`koruc`**. This skill is
a *map*, not the territory — it points you at the live artifacts that can't lie,
because they're generated from the test suite. When this file and a generated
artifact disagree, the artifact wins.

## Orient in 60 seconds

1. **Language in a page:** read `koru-tutorial.md` at the repo root. It's the
   LLM quick-intro — the rules, then a handful of worked examples. Read it top
   to bottom before writing any Koru.
2. **Compiler flags:** run `koruc --help`. The flags are self-describing; don't
   guess them.
3. **The language IS the test suite.** Tests in `tests/regression/` are the
   spec. When a prose note (including this one) disagrees with a passing test,
   the test is right.
4. **See a library's surface before you read it — `koruc <file> glance`.** It
   prints every module's events with full signatures, annotations, and
   `file:line`, in one screen (no `import` needed). Run it before opening a big
   source file so you know the *whole* shape — all nine of `std/store`'s CRUD
   events, not just the first block you happen to land on. `--app` drops
   `std`/`koru` to show only your code.

## The artifacts

- **`koru-tutorial.md`** — "Koru in a Page." Start here.
- **`koru-by-example.md`** — the full reference corpus: every passing test's
  source, verbatim, grouped by category, with per-category prose. It's large.
  Use the index near the top (category → line range) and `sed -n 'START,ENDp'`
  to jump, rather than reading linearly.
- **`CLAUDE.md`** at the repo root — the deep mental-model document. Read it
  when you need *why*, not just *what*.

## Mental model — the few things that will bite you

These cost hours if you don't know them. Each is expanded in `CLAUDE.md` /
`koru-tutorial.md`; here they're just named so you don't trip:

- **`koruc` is a BUILT BINARY, and a git operation does not rebuild it.**
  `/usr/local/bin/koruc` symlinks into `zig-out/bin/`. `src/*.zig` is compiled
  *into* that binary; `koru_std/*.kz` is read *at runtime* from the working
  tree. So a merge, checkout, revert, or branch switch moves both halves on disk
  and leaves you running an **old compiler against a new standard library**.
  The symptom is wrong emitted code — indistinguishable from a compiler bug, and
  it will send you reading passes that are fine. **`zig build` before any hand
  probe that follows a tree operation**, or run the suite, which builds first and
  cannot enter this state. One command settles it when in doubt:

  ```bash
  ls -l zig-out/bin/koruc          # older than your last src/ change? that's your bug
  ```

  `koru_std/compiler.kz` is where it bites hardest — the one place a rule
  implemented in `src/` is exercised *solely* through `koru_std/`, so a skew
  breaks self-hosting while hand-written tests stay green. Belief:
  `concepts/frag-a-stale-binary-lies-like-a-compiler-bug.md`.
- **Implement in subflows, not procs.** A tor is implemented by a *subflow* —
  pure Koru. Branch selection (mapping one tor's branches to another's, and
  `when`-guards) is a Koru act. For conditional selection use `~if(cond)
  | then |> ... | else |> ...` (a fast convenience over `when`; available once
  you import any `std` module). A `~proc …|zig { ... }` host body is the
  *escape hatch*, reserved for an actual side effect or collecting data across
  a call. If a proc body is only selecting a branch with an `if`, it wants to
  be a subflow.
- **`~` is parser mode, not a call — and only exists in host-embedded files.**
  In a `.kz`/`.kjs`, `~` switches the parser from the host language into Koru. It
  is NEVER written inside a Koru flow: once you're in a flow you stay in Koru,
  and a `~` mid-flow silently opens a second, unrelated flow (`320_047`). In a
  `.k` the character doesn't appear at all.
- **Punning is mandatory.** When a call argument's value is exactly the field
  name, write `f(n)` — the compiler rejects the redundant `f(n: n)`. Use a label
  only when the value differs from the field (`f(n: p)`).
- **Branches are equal — there is no happy path.** `| ok`, `| err`, `| done`
  are all just named outcomes. No success/error/Result framing. A tor with
  one branch `| err` is not "a tor that fails" — it's a tor whose only
  declared outcome is named `err`. A branch's meaning comes from the subflow
  that resolves it, not the compiler.
- **Koru is emit-only with the host.** Koru → host (Zig) is parse/check/codegen.
  The reverse doesn't exist — Koru never reads or introspects host source. Proc
  bodies are opaque strings forwarded to the host.
- **Phantom states are string-literal types.** `<open>` and `<opened>` are
  different types — the checker compares strings, not English. Check
  spelling/tense first when chasing phantom bugs.
- **Never model a big file from a fragment.** A 3 KLOC library's behavior is the
  sum of many sites; the block you happen to read tells you about *that block*
  and nothing else. `glance` the surface first, then read the specific sites you
  need — never extrapolate one `new`-block heuristic into "the model," and never
  tell the author their own code is wrong off a slice you skimmed.

## File forms

- **`.k`** — pure Koru, host-agnostic, and a **full program**: tors implement
  as subflows right there in the file, private tors included. **No `~`
  characters at all.** This is the default for a pure-Koru program.
- **`.kz`** — Koru-Zig: a valid Zig file where `~` switches the parser into Koru.
  Use it when you need host-level declarations or a `|zig` proc body.
- **`.kjs`** — the JS-host counterpart to `.kz`.
- **`part` — split a big module into sibling files.** A module's own file
  declares its parts: `part query` (or `~part query` in a `.kz`) joins every
  `store.query.k*` file — all host views — into the same module. The join is
  item-level, so locations and hostline routing stay per-file. Discovery is
  loud: a tag with no file is KORU201, never a silent miss. Parts are **flat**
  (a part file may not declare parts — promote to a directory module when a
  part outgrows its file) and the growth wall pins each file's line count and
  teaches the split when a file grows. **When a module file is getting big,
  split it with `part` before appending — the wall will ask at commit anyway.**
  Pins: `140_020`..`140_028`. `koru_std/store.kz` is the working example
  (a 1,690-line primary + 12 `~part` event files).

## Running tests

```bash
./run_regression.sh --status              # current snapshot, fast
./run_regression.sh --regressions         # failing tests + when they last passed
./run_regression.sh --cache --parallel 8  # full suite, cached (use this to run)
./run_regression.sh 330_016               # one test
./run_regression.sh 330                    # a range
```

A test is a directory under `tests/regression/<CLUSTER>/<NNN_name>/` with an
`input.kz` (and/or `input.k`), plus markers: `MUST_RUN` + `expected.txt`
(positive) or `MUST_ERROR` + `EXPECT` + `expected_error.txt` (negative).
`MUST_ERROR` means *negative test*, NOT "a test that is currently failing."

**`--cache` / `--no-cache` is the RESULT cache — it has nothing to do with
zig's.** It decides whether prior verdicts are reused; it never makes the
compiler rebuild. After a compiler change use `--no-cache`, and know that the
rebuild you're relying on comes from the harness's own `zig build` step, not
from that flag.

**The `EXPECT` marker is matched `^EXACT$`, one bare token per line.** Write

```
FRONTEND_COMPILE_ERROR
```

not `EXPECT: FRONTEND_COMPILE_ERROR`. A malformed marker makes the harness read
a `MUST_ERROR` test as a *positive* one, so its correct refusal is reported as a
failure — a wall that fails when the thing it guards works.

**Test numbers have no allocator.** Two branches can mint the same `NNN_NNN` and
neither finds out until merge, because `prose-check` wall C only sees duplicates
once both trees are present. Before minting, check the remote too:

```bash
git ls-tree -r --name-only origin/main tests/regression | grep -oE '[0-9]{3}_[0-9]{3}' | sort -u
```

Pinning a bug as a `MUST_ERROR`: `expected_error.txt` is matched by concatenating
all its lines (`tr -d '\n\r'`) then `grep -qF` against `backend.err` — so it must
be a **single literal substring** of the actual error, not multi-line. `EXPECT`
names the stage: `BACKEND_COMPILE_ERROR` catches any Stage-B failure;
`BACKEND_EXEC_ERROR` is a Stage-C runtime/coordination error and needs the
`expected_error.txt` substring to actually pin it. (See `320_047` for a worked pin.)

## How a compile actually runs (for reading failures)

`koruc input.kz` is metacircular — one invocation runs four stages. `EXPECT`
values in negative tests map to where the failure is expected:

- **A — `koruc` (Zig):** parse + emit the pipeline as Zig. `FRONTEND_COMPILE_ERROR`
- **B — `zig build` backend:** compile that. `BACKEND_COMPILE_ERROR`
- **C — backend runs:** the real semantic checking (shape, flow, phantom)
  happens here, in Koru. `BACKEND_RUNTIME_ERROR`
- **D — `zig build` output:** compile the final user binary.

For capability probing — "does this grammar compile" — `koruc -c input.k`
checks only (measured 0.18s vs ~60-90s for a full `-o` emit+build chain).
Default to `-c` when iterating on diagnostics; pay the build only when you
need `output_emitted.zig` or a run.

Most semantic passes are wired in from Koru code in `koru_std/`, not `src/` —
grep both when hunting where a check lives.

## Pinning a suspected compiler gap — the procedure

A pin is a claim: "this program should do X; today it does Y." The failure
mode is pinning the shape you *suspect* instead of the diagnostic the
compiler *emitted* — ae824c92e pinned two "branch-yield gaps" whose inputs
died at PARSE005 punning and whose claimed shapes compiled and ran fine.
Work the procedure in order; steps 3–5 are enforced by
`scripts/test_input_walls.sh` at commit time.

1. **Start from the real failure's diagnostics.** When a consumer compile
   fails, the pins come from the errors it printed — minimize THOSE, not a
   nearby shape that looks suspicious. The error list is the map; guessing
   the cause from the file's outline is how you pin the wrong wall.
2. **Repro by deletion, not authorship.** Delete everything from the real
   program that isn't needed for the failure. A hand-written "minimal"
   repro drifts from the failing shape (wrong chain position, wrong
   spelling) and stops reproducing the thing it claims to pin.
3. **Compile the repro this session.** `koruc -c` for frontend questions,
   full `koruc` when the claim is semantic or emitted-code. Paste the
   compiler's ACTUAL first diagnostic into the header verbatim — the pin
   must fail with the diagnostic it names, verified now, not assumed.
4. **Check the number.** `git ls-tree -r --name-only origin/main
   tests/regression | grep -oE '[0-9]{3}_[0-9]{3}' | sort | uniq -d` plus
   the local tree — collisions are already in the tree (400_214/215,
   400_225/226, 100_089) and the suite tolerates them, but don't add more.
5. **Mark it.** Known-red aspirational → `TODO` marker (parked, excluded
   from the tally). Pinning today's wrong diagnostic → `MUST_ERROR` +
   `EXPECT` + `expected_error.txt` with the literal substring. Landed →
   positive markers. A bare `input.k`-only dir is an unpinned positive
   test — it fails every board forever.
