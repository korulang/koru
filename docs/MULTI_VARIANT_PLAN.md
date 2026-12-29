# Multi-Variant Plan

## Cascading variant selection · 29 December 2026

Working tree on `variants/cascading-selection` from `80c22dad3`.

A build profile can change the implementation of a bare tor call while
leaving the application and explicit reference calls alone. For example,
in the [Odin example](../examples/differential/odin/variants.py), replace
the existing fast mapping with this block and build with `--build=fast`.

```koru
[build(fast)]std/build:variants {
    "*":            ["zig"],
    "input:*":      ["bend", "zig"],
    "input:invert": ["missing", "odin", "zig"]
}
```

`std/build:variants` is a branchless compile-time declaration. Omit the
former `configured`, `skipped` and `invalid-event` arms. An inactive
profile has no effect. An unknown exact tor in an active profile fails
both compilation and `glance` with KORU126 and the offending name.
Use `glance` to inspect the winners.

The exact rule wins. There is no `invert|missing` body, so the bare
`invert(value: 128)` selects Odin. An explicit `invert|zig(value: 128)`
still selects Zig. Without the flag the block is skipped.

### Resolution

1. The existing build flags activate blocks. For each tor, exact names
   take precedence over `module:*` and then `*`, regardless of row or
   block order. Use either slashes or dots in module paths. Global rules
   skip the compiler's `koru` and `std.*` modules. Wildcards skip
   `comptime` and `norun` declarations.
2. An exact string mapping keeps the original strict selection behavior.
   A list tries declared bodies in order. A proc needs a supported emitter
   or provider. A named subflow can match its own variant. An exhausted
   wildcard contributes no choice for that tor. An exhausted exact list
   fails. Incompatible choices at the same specificity fail with KORU126.
3. A missing tool for a selected provider is an error. Selection does
   not install tools or probe executables. An explicit comparison may
   require providers that production calls never use.

[std/build:variants](../koru_std/build.kz) and
[glance](../src/main.zig) use the [same resolver](../src/emitter_helpers.zig).
Use `koruc input.k --build=fast glance --app` to see the winners and
`koruc input.k deps --build=fast` to check requirements.
[Selection identity](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8241_selection_identity/input.k)
and [cascading selection](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8243_cascading_selection/input.k)
use different results to distinguish implementations. The
[inspection checks](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8243_cascading_selection/post.sh)
also reverse the blocks and check that an idle provider stays idle.

Future options include qualified path prefixes, purity and hardware
predicates, and explaining rejected candidates in `koruc explain`.

### Separate experiment · measured selection

Keep ordered preference deterministic. A future `fastest` policy would
need a named workload and correctness oracle. The current
[equivalence generator](../koru_std/testing.equivalent.kz) samples seven
inputs for pure unary i32 operations. A passing sample alone cannot
justify arbitrary substitutions. Reject wrong results before timing.
Record the target, toolchains, input distribution, measurements and
winner so a regular build can replay the choice. Check the whole
application too, since the fastest isolated kernel may lose in context.

## Decision · 23 December 2026 · Built-in variants for one executable

**Koru owns the tor contract. The compiler may hardcode how to build and
link compatible implementations of that contract.** Start with Zig, MLIR,
LLVM IR and Odin in a single native executable. Zig assembles the program.
Choosing Odin for one operation leaves the caller and the rest of the
program alone.

The test for adding a variant is whether the toolchain can call it under
the declared contract on the target machine. For native objects that means
compatible data layout, calling convention and runtime requirements. For a
GPU kernel it means embedding the device code and generating the host
dispatch that delivers the declared result. Each path can have its own
compiler logic. Keep the vocabulary after `|` open for other implementations.

With the required tools available, the entire user command is

```sh
koruc program run
```

`koruc` must resolve the selected implementations, check their toolchains,
generate the bindings, compile, link and run. Built-in variants require
no application-supplied provider, Python adapter or separate build command.
An idle alternative requires no tool. If a selected implementation cannot
run, name the operation and variant and explain why. Never silently switch
to the default.

This supersedes the provider requirement for Odin in the December roadmap
and brings compatible linking into scope. Imported providers remain useful
for extensions.

### Acceptance check

Run one program that exercises all four paths. Give the selected Odin
implementation and the explicit Zig reference deliberately different
results. Verify the linked LLVM and MLIR code runs. For GPU selection,
compare an explicit `|mlir[gpu]` call with a bare kernel call selected by
`std/build:variants`. Check the embedded shader and dispatch in both builds.
A CPU loop can produce identical numbers.

The mixed probe on `main` at `e2ab4114c054fe2fe8db42dc26c5e07ef070e644`
with local changes used the [imported Odin provider](../examples/differential/odin/scriptless/index.kz)
and the [GPU regression](../tests/regression/300_ADVANCED_FEATURES/390_KERNEL/390_105_self_mlir_gpu_runs/input.k).
Odin returned 127, Zig returned 128 and the explicit GPU call produced
101, 102 and 103. Moving the GPU choice to the build mapping produced the
same numbers through a CPU loop. That probe omitted LLVM IR and ran the
executable separately. The one-command check remains open.

## Roadmap · 18 December 2026

Working tree reviewed on `recwar/collapse-land` at `e9a07c12f` with local
changes. The six-language example is local and untracked at this writing.
This section proposes the next work. The May plan below records the earlier
file layout and migration decisions.

**Keep the consumer unchanged.** A caller writes `invert(value: n)`. A build
can choose one implementation. A comparison can request several. A library
can carry an implementation whose language nobody on this machine understands.
The same principle applies to traversal. A consumer receives an item through
an effect. The producer decides how to reach that item.

### What the next build should demonstrate

Use one application, one imported library and one unchanged call to
`invert`. Start from the [Odin example](../examples/differential/odin/input.k).
Keep its explicit calls as an independent test harness. Put the new ordinary
consumer in a regression alongside [8241](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8241_selection_identity/input.k).

| Request | What the user should see | Work the toolchain should do |
|---|---|---|
| Inspect the application | Each declaration, its originating module, provider if known, and selection reason if any | Preserve unknown bodies. Run no external compiler or installer. |
| Build the Zig selection with Odin absent | A working program and an idle Odin alternative | Leave Odin out of the required dependencies and object jobs. |
| Select Odin with its provider available but the executable missing | The call, selected variant, provider, missing tool and installation route | Diagnose before invoking the object builder. Use the existing dependency installation command when requested. |
| Build after satisfying the requirement | The same call now executes Odin | Request and link the Odin symbol once. Check its output independently. |
| Compare Odin and Bend | Both implementations and the same replayable inputs | Detect an injected wrong answer, reduce it to one input, reproduce in standalone Odin. |
| Select the unknown sibling | An unresolved-provider diagnostic naming the operation, variant and selection site | Never substitute the primary implementation. Unselecting it restores the working build. |

### 1. Make selection observable from discovery through linking

**First deliverable.** Extend the existing regression coverage with the table
above, starting with the two single-implementation builds. Give the two
implementations deliberately distinct results in the selection test. Equal
answers would hide a fallback. Use a recording provider to catch unwanted
invocations, including during inspection. Run from a clean build directory.

Today [std/build](../koru_std/build.kz) interprets invocation metadata, source
and program at compile time. [ProcTargets](../src/emitter_helpers.zig) holds
bindings, selections and requested symbols. The dependency query
(`needsVariant`) runs before test expansion and recognizes particular flow
shapes. The object plan (`writeLinks`) uses symbols requested during emission.
These are different sources of evidence. A generated call is the case most
likely to expose disagreement.

Design one way for a transform to declare which implementations it will
request before it emits code. Start with `test.property.equivalent`. Reuse
the registry and expose the reason in `glance`. Compare predicted requirements
with emitted jobs for direct calls, build selections, generated comparisons
and an unused selection. Record legitimate differences such as a proof tool
that produces no linkable object. Decide explicitly whether an unused build
mapping alone creates demand. I propose requiring a reachable use or an
explicit verification request.

### 2. Make Odin reusable across projects

Move reusable tool invocation, supported signatures and scoped requirements
into an importable provider using [8240](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8240_library_variant/README.md)
as the model. Keep the application's `pixel.odin` and its bindings local.
Prove reuse from a second project with a different operation. Start with
native scalar calls. Refuse unsupported signatures before linking.

Keep the full variant identity through selection and symbol generation.
For `zig[alt]`, resolve the provider by `zig` and the implementation by
`zig[alt]`. An unknown name remains inspectable. A qualifier alone conveys
no promise about performance.

**Decision before automatic discovery.** Which provider locations can supply
executable build commands? Start with explicit imports and the existing
catalog. Try conventional discovery from a configured library root only
after inspection can show provenance and conflicting bindings. Test a
transitive import and two providers claiming the same tag. A spelling in
source alone must never trigger an installation.

### 3. Put the primary backend under the same rules

Keep `--lang` for whole-program selection and `--build` for configurations.
An object provider may implement one operation without knowing how to emit
an entire application. Describe those capabilities separately in the
[target catalog](../koru_std/target.kz). Keep Zig as the default.

Trace the existing [emission dispatch](../koru_std/compiler.emission.kz)
and [driver](../src/main.zig) before changing either. Test implicit Zig,
explicit Zig, C#, JS and an unknown primary. Distinguish Zig used to build
the compiler from Zig selected for application code. Success means the
catalog can explain why each emitter is active, including a build in which
Zig is absent as an application provider. The large Zig emitter can stay
where it is.

### 4. Turn the differential spike into a reusable tool

Give an existing Odin package a comparison against Bend without rewriting
its application. Keep input generation, replay, reduction and reporting in
the [existing differential runner](../scripts/differential.py). Keep
language-specific compilation and runtime setup in providers.

The local spike links six byte implementations. Its Bend 2.0.5 adapter
depends on an internal generated function, and Lean uses a shared runtime.
Require a supported calling convention or a checked version-specific
adapter before expanding the supported surface. Specify integer overflow,
ownership and observable effects before comparing wider contracts.
Report agreement on inputs, proof of a definition and verification of
recorded observations separately. A proof about the F* definition does
not prove the Odin compiler, ABI or implementation correct.

### 5. Keep ordinary Koru performance measurable throughout

Run this alongside each milestone. Preserve the ordinary entries and
compare them under the same protocol on the same machine.

| Question | Existing evidence | Check |
|---|---|---|
| Does a separate producer cost a call per item? | Adjacent `koru-benchmarks/suites/iteration-models`, `producer-split` and `fms-range` | Check equal work and outputs, inspect the optimized inner loops and measure both. The original split entry currently hits KORU054 on an optional discarded arm. |
| Where is a bound established? | Osprey `textstats`, [control](../koru_std/control.for.kz) and [read-lines](../koru_std/io.kz) | Follow a delivered character and a separate explicit index. Check empty input in a checked build. ReleaseFast alone cannot demonstrate a bounds proof. |
| Which addresses can coincide? | [Symmetric pairwise test](../tests/regression/300_ADVANCED_FEATURES/390_KERNEL/390_042_pairwise_symmetric/input.k) | Verify distinct endpoints within a pair. Different pairs can share an endpoint. Preserve update order unless independence is established. |
| Can idiomatic code reach the same performance as C? | Adjacent Osprey board and its comparator labels | Compare ordinary serial ports first. Keep parallel, algebraically rewritten, allocation-mismatched and hand-specialized results separate. |

For each change, run focused positive and negative cases first. Before
sign-off, run the full Koru ceremony, compare against the recorded baseline
and account for every new regression. Keep compiler revision, working-tree
changes, target, build mode, oracle and timing protocol with the results.

**Deferred.** Selection syntax and colon parsing, a new variant dimension,
automatic downloads on discovery, and a general foreign ABI. None is needed
to demonstrate the first build.

---

## Original plan · May 2026

See [Differential testing](DIFFERENTIAL_TESTING.md) for a runnable Zig and Lean 4 comparison, a proof over the emitted definition, and a proposal for comparing event histories and visual output.

A design + implementation plan for making Koru genuinely multi-variant at the language and file-system level. Captures decisions from a design conversation on 2026-05-21 so future sessions can execute without reconstructing the rationale.

**Naming note (renamed 2026-05-22):** Previously titled "Multi-Host Plan." The framing was wrong — "host" implied different machines, but Zig, C, and GLSL variants all run on the same host (CPU+GPU on one machine is still one host). The real axis is **variants**: multiple implementations of one event contract, possibly differing in host language, possibly differing in target processor, possibly both. "Host language" remains a correct term for the language a variant's body is written in; "multi-host" / "cross-host" / "inter-host" have been replaced by their "-variant" counterparts throughout.

**End state:** Koru is a bounded contract (events, flows, types, obligations) that can talk to multiple host languages simultaneously, with file-system organization that reflects which variant owns which implementation. Zig is the current default host language, but the language stops privileging it at every layer.

---

## Context

Today, Koru has a `~proc name { ... }` form where the brace body is host-language code (Zig by convention). It also supports `~proc name|variant { ... }` for multi-variant implementations (see `tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/`, especially `8201_variants_basic` and `8205_zig_and_gpu_variants`). The variant system treats variant strings as opaque — `|zig`, `|gpu`, `|js` all work, and bodies can be in different host languages because proc bodies are opaque to the Koru parser (see this repo's CLAUDE.md, "Koru is emit-only with the host language").

What's missing:

- Naked `~proc name { ... }` defaults to "Zig body" implicitly. The language privileges Zig at this layer.
- All files share a single `.kz` extension. The "this file is Koru with Zig bodies" convention is implicit.
- Migration between host languages requires polyglot files with Zig and GLSL and JavaScript side by side.

---

## Design moves

Four design choices, each independently motivated, in service of the same goal: make Koru's multi-variant story load-bearing at every layer instead of opt-in.

### Move 1: Variant-mandatory (parseable but unresolvable)

Make `~proc name { ... }` (no variant) parseable but **unresolvable**.

- **Parser unchanged.** The grammar still accepts the bare form.
- **Semantic rule (new):** if no variant string is declared on a proc, no call site can resolve to it. The bareword proc is dead until something explicit (a variant tag, a build mapping) points to it.

**Why:**

- The "default to Zig" pattern hides what's actually happening — the body is in a *host language*, and which host language is a real choice. Implicit defaults that hide choices are the same shape as Koru's other ceremony rejections: `| name { x: T }` rejected (use `| name T`), solo `| done` branches rejected (use void), mid-chain comments rejected (KORU010). Same principle: when the implicit shortcut hides what's happening, the explicit form is the only legal form.
- Extends the "branches are equal" principle one level down: no host language is privileged. Zig is one variant of many.

**Why parseable-but-unresolvable, not illegal:**

- Reserves the bareword form for a future **universal body language** in pure Koru that compiles to any host language. If that ships, `~proc compute { ... }` becomes "the body is in Koru's portable language; emit for any target." The syntactic slot is held now without committing what fills it later.

### Move 2: Multi-extension file layout

Introduce file extensions that name the host language:

- `.k` — pure Koru. Event declarations, types, obligations. **No proc bodies.**
- `.kz` — Koru with Zig bodies. As today.
- `.kjs` — Koru with JavaScript bodies.
- `.kc`, `.kgpu`, etc. — Koru with C / GLSL / CUDA / etc. bodies.

The convention: K + host-language abbreviation. The parser doesn't care which file something is in; the file extension is purely organizational.

**Why:**

- The contract has a single source of truth. The `.k` file holds the event signature *once*; each host language's implementation lives in its own file. Implementations can't drift from the contract because the contract is one declaration, not many.
- Migration becomes mechanical. Extract events to `.k`, write a `.kjs` alongside the `.kz`, cross-test, deprecate. Each step is small.
- Cross-variant property testing falls out: `compute|zig` in `compute.kz` and `compute|js` in `compute.kjs` can be fuzzed with the same inputs, equivalence checked.
- The file extension signals cognitive mode. Opening `foo.kjs` tells you "JavaScript inside braces." Opening `foo.k` tells you "no host language, this is the contract."

### Move 3: Contract uniqueness rule

If a `.k` file in a module declares an event, no sibling implementation file in the same module may re-declare the same event.

**Why:**

- Enforces "single source of truth for the contract." Without this rule, the `.k` file would be decorative.
- Composes with Koru's partial-program tenet: an event declared in `.k` with no implementation in any companion file is fine, as long as nobody calls it. Migration states are always valid.

### Move 4: Migration tool

Ship `koruc make-portable <file.kz>` (or similar): given a `.kz` file, extract all event declarations to a sibling `.k` file, leave the proc bodies in `.kz`.

**Why:**

- Mechanical migration without a big-bang rewrite. Run the tool, get a working state with the contract extracted, iterate from there.

---

## Explicitly deferred

**The universal body language.** Move 1 reserves the syntactic slot for it; Move 2 reserves `.k` as its natural home. **We are NOT implementing it in this work.** It's a much bigger piece for later — a real Koru-native body language that compiles to multiple host languages. The reserved slots make it forward-compatible; nothing in this plan commits to building it.

**Inter-variant linking compatibility.** The capability where `foo|c` and `bar|zig` can be auto-linked because they share C ABI, or `foo|js` and `bar|ts` can interop because they share a runtime. Build-step rules for compatible-implementation pairing. Mentioned in the design conversation as something the architecture enables; not in this plan's scope.

---

## Implementation phases

Each phase is independently shippable. The partial-program tenet means intermediate states are valid: nothing breaks if Phase 1 lands but Phase 2 hasn't.

### Phase 1: Variant-mandatory — **LANDED 2026-05-22**

Landed on `main` across commits `70905a38` (sweep), `6511e5af` (resolver), `5083e05a` (followup), `00e2243f` / `ca0bba25` (test-fixture corrections). Final suite state: **507/540 in-scope passing (93.9%)**, identical failure count to pre-Phase-1 baseline (22 pre-existing failures, none introduced).

**What shipped:**

- New error code `KORU110` in `src/errors.zig` ("Variant" category, gap-filling between `KORU100` binding and the unused-200 range).
- New check in `src/flow_checker.zig` (`validateInvocationResolution` + `checkInvocationVariants`): for each invocation in a flow, walk all `proc_decl`s (top-level + inside `module_decl.items`) matching the path. If at least one matches AND every match has `target == null` → emit `KORU110` with a teaching hint suggesting `|zig`.
- 1321 bare `~proc` declarations across `koru_std/` + `tests/` + sibling repo `orisha/lib/` tagged with `|zig`. `dist/` excluded (gitignored, regenerates).
- Two new regression tests under `tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/`: `8211_bare_proc_call_site_fails` (MUST_FAIL + pinned `expected.txt`) and `8212_bare_proc_no_call_site_succeeds` (COMPILE_ONLY, partial-program tenet).

**Decisions made during implementation:**

- **Abstract events exempt.** Procs implementing an event annotated `[abstract]` are skipped — the abstract-override mechanism is a distinct resolution path. Exemption lives in `checkInvocationVariants`: lookup the event via `findEventDecl`; if it has the `abstract` annotation, return without checking.
- **Single-variant auto-resolution = YES.** Already true in practice after the sweep — every event has its `|zig` variant and the existing emitter picks `|zig` as the default when no variant is registered. No emitter change needed for Phase 1.
- **Colon-qualified `~proc name:event { ... }` not retagged.** The abstract-event-override syntax (e.g. `~proc input:greet`) is exempted via the `[abstract]` event annotation, not via path inspection. The parser inconsistency where `is_impl` isn't set on `ProcDecl` (it is on `Flow`) is a separate known issue, deferred.
- **Multi-variant disambiguation deferred.** The case `|zig` + `|gpu` + bare call site → ambiguous. Existing emitter handles it via the "default to zig" path; tightening that is a follow-up beyond Phase 1's scope.

**Followup lessons learned (read these before the next big sweep):**

1. **Original regex was too narrow.** `^~proc <name>` missed `~[pure] proc`, `~[comptime] proc`, `~[runtime] proc`, `~[inline] proc`, `~[comptime|runtime] proc`, `~pub proc`. Caught and fixed across 15 sites. Use this regex going forward:
   ```
   ^(~(?:pub\s+|\[[^\]]+\]\s*)+proc\s+[\w.*]+)(?![\w.*|:])    # annotated forms
   ^(~proc\s+[\w.*]+)(?![\w.*|:])                              # plain
   ```
2. **Programmatic `ProcDecl` constructions need `target` too.** Three sites synthesize ProcDecl directly: `koru_std/kernel.kz` (lines 947, 1039 — `kernel_init_*` from the comptime kernel transform) and `koru_std/parser_generator.kz:179`. All three default `target` to null. Caused `KORU110` to fire at stage C with synthesized event names like `kernel_init_2255387733`. Any new transform that synthesizes procs must set `target = "zig"`.
3. **MUST_FAIL form-under-test is sacrosanct.** `tests/regression/000_CORE_LANGUAGE/020_EVENTS_FLOWS/020_012_reject_pub_proc` exists to verify `~pub proc` is rejected. The sweep mechanically tagged it `~pub proc greet|zig {`, then `expected.txt` was refreshed to match — the test kept passing but no longer exercised the form it claimed to. Restored. Captured in memory as `feedback_must_fail_sweep_exclusion.md`. Next sweep must skip MUST_FAIL files whose target line is the rejected form.
4. **Sibling-repo sweep needed too.** `~/src/orisha/lib/` had bare procs the koru sweep couldn't reach. Always cross-check sibling repos when koru regression tests import them (e.g. `350_*` orisha router tests).

### Phase 2: Multi-extension file discovery — **LANDED 2026-05-22**

Landed on branch `phase-2-multi-extension`. Final suite state: **511/544 in-scope passing (93.9%)**, identical failure count to pre-Phase-2 baseline (22 pre-existing failures, none introduced; +4 new tests under `100_MODULE_SYSTEM/140_FILE_LAYOUT/`).

**What shipped:**

- New `src/file_types.zig` (~60 lines including 4 unit tests). Canonical extension list — longest-first ordering for greedy matching:
  ```zig
  pub const koru_extensions = [_][]const u8{ ".kgpu", ".kjs", ".kz", ".kc", ".k" };
  pub fn isKoruFile(name: []const u8) bool;
  pub fn koruExtensionOf(name: []const u8) ?[]const u8;  // longest-first match
  ```
  Hardcoded list — pure module, no `config.zig` coupling. Wired into `build.zig` with its own `file_extension_tests` target (the name `file_types_tests` was already taken by an unrelated File/EmbedFile AST test).

- **`src/module_resolver.zig`** — two new helpers consolidate the previous "needs_ext / allocPrint / access" dance:
  - `pub fn resolveKoruFile(allocator, base_path) !?[]u8` — probes Koru extensions on an absolute path.
  - `pub fn resolveKoruFileIn(allocator, base, name) !?[]u8` — probes extensions for `<base>/<name>`.

  All 8 callsites swapped (verified line numbers held). The line 601-606 absolute-path branch now does an `access()` it didn't before — old behavior was "blindly append `.kz` and return without checking" which masked broken imports as downstream file-open errors. Now returns `error.ModuleNotFound` cleanly.

- **`src/parser.zig`** — 4 sites (plan undercounted by 2): the original 357 and 7018, plus the parallel block at 7030 (non-aliased import namespace) and 7081 (directory enumeration). All swap `endsWith(basename, ".kz")` → `koruExtensionOf(basename)` with `basename[0..basename.len - ext.len]`.

- **`src/main.zig`** — 6 sites (plan listed 5):
  - Lines 945-950, 2806-2811 (was 938-940, 2799-2801): embedded raw Zig string literals emit a multi-line `endsWith` OR chain across all five Koru extensions. The generated backend binary must recognize Koru source files independently of the compiler.
  - Line 3190: `koruExtensionOf` swap.
  - Line 3245-3248 (the flagged wrinkle for parent_path) — strategy chosen: probe each extension at the caller via new `probeImportExtensions` helper.
  - Line 3321 (`index_path` builder for auto-import) — same wrinkle, same strategy.
  - Line 3405 (basename eql `"index.kz"` in submodule enumeration) — replaced with a stripped-basename equality check using `koruExtensionOf`.
  - Line 3438: `koruExtensionOf` swap for `submod_name`.
  - Line 3528 (loading `<dir>/index.kz` as the directory's source) — swapped to `resolveKoruFileIn(allocator, dir, "index")`.

- **Generator updates** (Phase 2 also touches the metacircular build emission). 6 places emit `build_backend.zig`-shaped code that declares the koru `src/` modules; each gained a `file_types_module` declaration and an `addImport("file_types", file_types_module)` on both `module_resolver_module` and `parser_module`:
  - `koru_std/build.zig`
  - `koru_std/build_backend.zig`
  - `koru_std/compiler.kz`
  - `koru_std/parser.kz`
  - `koru_std/interpreter.kz`
  - `koru_std/backend.zig` (the embedded `\\`-prefixed string template)

  Missing this is what broke ~470 tests on the first build — the koruc compiler itself compiled fine, but every test's metacircular backend compilation failed with `no module named 'file_types' available within module 'parser'`. The 6-generator update brought the pass rate back to baseline + 4.

**Tests (`tests/regression/100_MODULE_SYSTEM/140_FILE_LAYOUT/`):**

The plan suggested top-level `100_FILE_LAYOUT/` but `100_` was already taken — placed under `100_MODULE_SYSTEM/140_FILE_LAYOUT/` to keep related discovery tests together.

- `140_001_kjs_extension_import` — `.kjs` helper resolves as a sibling import (the analog of `110_001_file_import_basic`).
- `140_002_k_pure_contract` — `.k` file with only event declarations; COMPILE_ONLY (partial-program tenet).
- `140_003_directory_mixed_extensions` — directory containing both `alpha.kz` and `beta.kjs`; both load, both events emit output.
- `140_004_index_kjs_directory_source` — directory whose source file is `index.kjs` instead of `index.kz`; resolves correctly.

Back-compat is implicitly proven by the 507 pre-existing `.kz`-only tests continuing to pass through the new code paths.

**Decisions made during implementation:**

- **Probe order = match order.** Used the same longest-first ordering (`.kgpu, .kjs, .kz, .kc, .k`) for both extension recognition AND file-system probing. A separate probe order biased toward `.kz` would save 2 wasted stat() calls per legacy import, but adds dual-ordering complexity. The 2 stat() calls are negligible compared to actual file parsing; revisit only if profiling demands it.
- **Absolute-path resolution now fails loudly.** Old `resolve()` blindly returned the path with `.kz` appended without checking; downstream file-open errors hid the bad import. New behavior returns `error.ModuleNotFound` at resolution time, matching how other paths fail.
- **Probe-via-resolver helper lives in `main.zig`.** `probeImportExtensions` takes an alias-prefixed stem (`std/io`) and tries each extension through `resolver.resolveBoth`. Distinct from `resolveKoruFile`/`resolveKoruFileIn` which operate on filesystem paths directly. Different layers, different helpers.
- **Index-file probing extends to all sites.** `queueIndexImport` (3321), the submodule-enumeration skip (3405), and the directory-source loader (3528) all now know that `index.<ext>` may use any Koru extension, not just `.kz`. The `index` convention is now multi-extension-aware end-to-end.

**Followup lessons learned (read before any future addImport-style sweep):**

1. **Generator sweep must accompany source sweep.** Anything that adds a new module to `src/` must also propagate the declaration through all 6 metacircular generators. The compiler itself building successfully says nothing about whether per-test backend compilation will succeed. Always run at least one regression test after a module addition before declaring the build clean.
2. **Plan-quoted line tables undercount.** The plan listed 8 + 2 + 5 = 15 sites; reality was 8 + 4 + 6 = 18. `grep -nE '"\.kz"|endsWith.*\.kz'` over the three files immediately surfaced the extras. Always grep before trusting a line-number table from a prior session.
3. **`index.kz` is a third-class identifier alongside `endsWith(".kz")`.** The literal string `"index.kz"` appears in basename equality checks and `allocPrint` calls; pure regex sweeps for `\.kz` miss them. Grep both `\.kz` and `index\.kz` patterns.

### Phase 2.1: Companion-file loading — **LANDED 2026-05-22**

Companion siblings now merge into one module. `helper.k` + `helper.kz` as the layout Move 2 promised works end-to-end. The captured failing test `140_005_companion_k_and_kz` passes; the FILE_LAYOUT subset is **5/5 passing**. Adjacent ranges (100/110/120/130) unchanged from pre-fix baseline.

**What shipped:**

- **`src/module_resolver.zig`** — new `findCompanionFiles(allocator, primary_path) ![][]u8` (~lines 51-90). Given a resolved primary path, returns every sibling in the same directory sharing the stem with a different Koru extension. Caller owns each path and the outer slice. Empty slice (not null) when no companions exist.
- **`src/main.zig`** — new top-level `LoadedFile` struct + `loadFileWithCompanions` function (~3580-3670). Two callsites switched from inline `loadFile` to `loadFileWithCompanions`:
  - `processImport`'s `ONLY file` branch (canonical entry point for the test case).
  - The directory-loader's `index.<ext>` parse (so `index.k` + `index.kz` companions also merge).
  The inline `loadFile` struct-const inside `processImport` was deleted (it became the sole helper inside `loadFileWithCompanions`).
- **`src/parser.zig`** — `module_resolver_mod` added as a const import (line 8). `parseAndRegisterImport` (~7095) now calls `findCompanionFiles` after `parseAndRegisterSingleFile` for the primary, then parses each sibling under the same namespace so early event registration sees both.

**Strategy chosen:** Strategy 2 from the plan (post-resolve companion sweep). `ResolveResult` stayed single-file; the symmetry break is contained at the parse/load layer. Confirmed by reading `resolveBoth`'s 8 callsites — most just want "the canonical path I asked for"; companion-loading is a module-load concept, not a path-probe concept.

**Decisions made during implementation:**

- **Merge in the arena.** `parse_allocator` is an `ArenaAllocator`, so concatenating `source_file.items` and `module_annotations` into new arrays leaves the per-file originals as orphan slices — the arena owns the memory and reaps everything. No double-free risk because `ImportedModule.deinit` already doesn't free `source_file.items` (downstream takes ownership; the comment on the existing struct documents this).
- **`public_events` is allocator-owned**, not arena-owned. Freed explicitly per-companion after its elements are appended into the merged list.
- **`main_module_name` from the primary wins.** Companions contribute items only; module identity comes from the resolver's first-hit, same as before the fix.
- **Module annotations merge by concatenation.** If both files declare module-level annotations, both lists are kept. Benign for the only-companion case the test exercises (`.k` declares no annotations); revisit only if a real-world pair fights over conflicting module annotations.

**Followup lessons / open follow-ups:**

1. **Directory-enumeration companion case is not yet tested.** The plan flagged `lib/contract.k + lib/contract.kz` (inside a directory imported as a whole) as a case to verify. Current behavior: each file becomes its own submodule with the same `logical_name`. The parser's transitive-import path namespaces them identically, so parser-side event registration works, but `main.zig`'s `loadSubmodules` (~3409-3488) still produces two `ImportedModule`s sharing a logical name. A 140_006 test covering `~import app/lib` where `lib/` contains a companion pair would surface whether this matters in practice. Held back from this commit to keep scope tight.
2. **Backend embedded string template untouched.** `main.zig:945-950, 2806-2811`'s `endsWith` OR chain just recognizes Koru source files — it does not pair them. The metacircular backend re-resolves through `koru_std/compiler.kz`, which itself goes through `module_resolver.zig` (now companion-aware). No propagation needed at the backend-string layer.
3. **No generator sweep required.** Adding a function to existing `src/module_resolver.zig` doesn't change the module dependency graph. `parser_module.addImport("module_resolver", ...)` was already wired (`build.zig:86`) via Phase 2's sweep, and the 6 metacircular generators inherited that wiring at the same time.

---

### Phase 2.1 (original PENDING design notes, kept for history)

**The bug:** `src/module_resolver.zig` `resolveKoruFile` (lines 15-27) and `resolveKoruFileIn` (lines 33-49) both loop `file_types.koru_extensions` and `return` on the first hit. Probe order is `.kgpu, .kjs, .kz, .kc, .k`. When `helper.k` and `helper.kz` both exist, `.kz` is the first hit and `.k` is silently invisible — never opened, never parsed, never registered. The contract file is dead weight on disk.

**Why this is Phase 2, not Phase 3:**

The original plan put this under "Phase 3 preconditions" because Phase 3's check needs both files visible to compare them. But the breakage exists today, in Phase 2, regardless of whether Phase 3 ever ships:

- Move 2 promised (line 54): *"The `.k` file holds the event signature once; each host language's implementation lives in its own file."* That promise is false today.
- Phase 4's migration tool (`koruc make-portable`) would produce a `helper.k` + `helper.kz` pair as its canonical output. Today that output is silently broken — the `.k` file produces nothing.
- A test exists for `.k`-only contracts (`140_002_k_pure_contract`, COMPILE_ONLY, partial-program tenet). There is no test for `.k` + `.kz` as a working sibling pair — that's the gap.

**Failing test (entry point):**

`tests/regression/100_MODULE_SYSTEM/140_FILE_LAYOUT/140_005_companion_k_and_kz/` — `.k` declares the event, `.kz` declares the proc, `input.kz` calls through. Expected SUCCESS; today fails because `.k` is invisible. Land this test in the suite first as a captured regression; implement the fix in a separate session.

**Where the fix actually lives (architectural note):**

`resolveKoruFile` (`src/module_resolver.zig:15-27`) is a pure path-probing helper — it stat()s candidate paths and returns the first hit as `?[]u8`. The 8 callsites of `resolveKoruFile` / `resolveKoruFileIn` (lines 415, 464, 583, 614, 646, 682, 716, etc.) each take that single path and hand it to whatever parses/loads modules. The companion-loading bug is therefore NOT inside the resolver — it's at the *next* layer, the one that turns "resolved file path" into "parsed module AST."

So the two strategies below differ in where the symmetry break lives:

1. **Resolver returns a list.** `resolveKoruFile` / `resolveKoruFileIn` become plural (`resolveKoruFiles` / `resolveKoruFilesIn`), returning every matching companion path. `ResolveResult` likely grows from `{ file_path, dir_path }` to carry multiple file paths. Every callsite changes to iterate. More invasive; symmetric — the resolver itself becomes companion-aware.
2. **Post-resolve companion sweep.** Keep the resolver returning the first hit. Add a *single* injection point at the parseModule/processImport layer that, given a resolved primary file path, explicitly looks up siblings sharing the stem and parses them as additional sources for the same module. Less invasive — only the one merge point changes. The asymmetry is contained.

Strategy 2 is probably the better fit given the current shape — `ResolveResult` is single-file by design and changing that ripples through the 8 callsites for what is really a "discover companion files at module-load time" concern. But verify by reading the parse/load layer first; either strategy is defensible.

Either approach must preserve today's behavior for the common case (only one file in the stem exists).

**Other things to verify during implementation:**

- **Module-name derivation.** When `foo.k`, `foo.kz`, `foo.kjs` all exist in the same directory, the module is `foo` and all three contribute. Verify the merge path treats them as one canonical namespace (confirmed in the plan's open questions, line 285).
- **Directory submodule enumeration.** `parser.zig:7081` and the directory loader in `main.zig:3528` walk directories listing files. Companion pairs inside a directory (`lib/contract.k` + `lib/contract.kz`) need the same companion-loading rules as top-level siblings.
- **`backend.zig` and the embedded string template.** The generated backend's `endsWith` OR chain (`main.zig:945-950`, `main.zig:2806-2811`) recognizes Koru source files but does not pair them. If the backend has its own enumeration logic, companion-loading needs to be propagated there too.

**Baseline at handoff (2026-05-22 14:07 run):**

Full suite with `--no-cache --parallel 8`: **511/545 in-scope passed (93.8%), 23 failed.** Pre-Phase-2 baseline was 22 failures; the +1 is `140_005_companion_k_and_kz` (the captured bug). Every other failure matches the existing list. The rename sweep (multi-host → multi-variant) and the plan reframe introduced zero regressions. The next session starts from a clean baseline with the failing test as its anchor.

### Phase 3: Contract / implementation event location rule

**Refined 2026-05-22** after a design conversation that narrowed the original "no events at all in implementation files" framing into a pub/private split. The narrower rule preserves subflow ergonomics while still making the public surface of a module a literal file you can read.

**The rule (two statements, fire as a pair):**

1. **Events in `.k` must be `~pub`.** Private events in `.k` are illegal. A private declaration in a contract file is dead syntax — no procs live in `.k` (those are implementation), so nothing inside `.k` can call a private event, and nothing outside can see it.
2. **When `.k` exists, sibling implementation files (`.kz`, `.kjs`, `.kc`, `.kgpu`) cannot declare `~pub event`.** They can still declare non-public events — internal subflow scaffolding is preserved. Public events live in `.k` exclusively.

**Both rules fire only when `.k` is present in the module.** No `.k`? Today's behavior holds: implementation files can have public events freely. The rule is opt-in per module, and migration cost is zero — existing single-file `.kz` projects keep working.

**Orthogonal to variants — explicitly:** A single `.kz` containing `~proc foo|zig { ... }`, `~proc foo|gpu { ... }`, and `~proc foo|js { ... }` mixed inside is fine and will keep being fine. The rule is about *where public event declarations live*, not about which host languages a given file can mix. A `.kz` that's a companion to a `.k` can absolutely have variant-soup procs inside; what it can't have is `~pub event` declarations. The two axes (file-extension split vs in-file variant mixing) are independent organizational choices.

**Why pub/private (vs the original "no events at all" framing):**

- A bare "no events in implementation file" rule would force all helper events into the public `.k` contract OR force subflows to be inline-only. Both are bad: the contract gets polluted with internal scaffolding, or subflows lose composability.
- The pub/private split lets `.k` stay clean (only public events) while `.kz` keeps its private events for internal subflow plumbing. Implementation expressivity is preserved; public surface is still a literal file you can read.

**Preconditions (must land before Phase 3):**

Phase 2.1 (companion-file loading) must already be landed — the check has nothing to compare otherwise.

One additional precondition, small and useful regardless of whether Phase 3 ever ships:

1. **Registry collision hygiene.** The silent first-wins collision at `src/type_registry.zig:178-184` (`if (self.events.get(path)) |existing| { return; }`) needs to become a real error. Today, if two files in the same canonical namespace both register an event under the same path, the second is silently dropped. This masks the Phase 3 violation case (`.k` and `.kz` both declare `~pub event compute`) at the registry layer, so the Phase 3 check would only fire if it ran *before* registry population. Cleaner: registry hard-errors on unexpected duplicate registration; Phase 3's check fires earlier (during merge or shape-checking) and produces a domain-specific error before the registry sees the collision. Own small commit, fixes a "silent fallback" antipattern.

The registry fix removes silent masking from below; Phase 2.1's companion loading provides the inputs the Phase 3 check needs from above. Both must be in before the shape_checker change can do anything meaningful.

**Code changes (Phase 3 proper):**

- New error code: probably `KORU111` (continuing the variant-mandatory `KORU110` family). `KORU200` is already taken by ambiguous-module.
- Check location: shape_checker is the natural home — it runs after AST canonicalization and has access to all module items. Needs each `EventDecl` to carry its source file (probably already in `SourceLocation`; verify during implementation).
- Two checks, both fired per merged module that contains a `.k` file:
  1. Walk `.k` items, error on any `EventDecl` where `is_public == false`.
  2. Walk implementation-file items, error on any `EventDecl` where `is_public == true`.

**Estimated diff:** 30-50 lines in the shape checker pass + the `KORU111` definition + 2 test fixtures. The precondition (registry hardening) is another ~10 lines.

**Tests** (extends `tests/regression/100_MODULE_SYSTEM/140_FILE_LAYOUT/`):

- `MUST_FAIL`: `.k` file declares a private event (`~event foo`, no `~pub`) → `KORU111` "private event in contract file."
- `MUST_FAIL`: `.k` declares `~pub event compute`, `.kz` also declares `~pub event compute` → `KORU111` "public event in implementation file."
- `SUCCESS`: `.k` has `~pub event compute`, `.kz` has only `~proc compute|zig { ... }` and a private `~event _helper` for an internal subflow.
- `SUCCESS`: `.k` declares event with NO implementation anywhere (partial-program tenet).
- `SUCCESS`: `.kz` declares `~pub event` + proc inline, no `.k` file in module → works as today (rule is opt-in).
- `SUCCESS`: `.k` + `.kz` where the `.kz` mixes `~proc foo|zig`, `~proc foo|gpu`, `~proc foo|js` — the variant-mixing axis is orthogonal to the contract-split axis.

**Open questions to resolve during implementation (don't pre-decide):**

1. **Imports in `.k` for typed payloads.** An event like `~pub event create_user { role: Role }` references a user-defined type. If `Role` lives in another module, `.k` would need to import. The two-rule Phase 3 doesn't restrict imports, so this isn't blocked — but the natural extension is "contracts can import other contracts (other `.k` files)." Defer the decision; cross the bridge when a test demands it.
2. **What else belongs in `.k`?** The design conversation deliberately narrowed scope to events. Whether `.k` should also be restricted to *only* events (no top-level Zig blocks, no annotations, no module-level constants) is a separate question. Address piecemeal as the need arises.
3. **Inter-variant implementation pairing.** If `.k` + `.kz` + `.kjs` all coexist, and `.kjs` only implements *some* of the events declared in `.k`, that's a partial-program state — still legal, only the uncalled events stay unresolvable per Phase 1's rule. Confirm during implementation that the resolution check handles this gracefully (it should already, since variant resolution is per-call-site).

### Phase 4: Migration tool

**Scope:** `koruc make-portable <file.kz>` extracts events to `<file.k>`, leaves proc bodies in `<file.kz>`.

**Code changes:**

- New subcommand in `src/main.zig` (the command-parsing area near line 1382).
- Reuses existing parser to walk the AST, splits event declarations from proc declarations, writes the two files.

**Estimated diff:** ~200 lines for the tool + tests.

**Tests:**

- Round-trip: `make-portable foo.kz` → `foo.k` + `foo.kz` → compiles identically to original `foo.kz`.
- Idempotence: running `make-portable` twice does nothing the second time.

---

## Testing strategy

Phase-by-phase regression tests as outlined above. The existing variant test suite (`tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/`) is the natural home for Phase 1 additions. Phases 2-3 get a new directory under `tests/regression/100_FILE_LAYOUT/` or similar. Phase 4 lives under tooling tests.

**Cross-variant property testing as a capability** falls out of the design but doesn't need its own implementation — once you can declare `compute|zig` and `compute|js` in sibling files, the test framework can already fuzz both with the same inputs and assert output equivalence. No new test infrastructure needed.

---

## Sequencing

1. **Phase 1 — LANDED 2026-05-22.** Variant-mandatory resolution rule (KORU110).
2. **Phase 2 — LANDED 2026-05-22.** Multi-extension file discovery.
3. **Phase 2.1 — LANDED 2026-05-22.** Companion-file loading. Captured failing test `140_005_companion_k_and_kz` now passes; the `.k` + `.kz` sibling layout works end-to-end.
4. **Phase 3 precondition: registry-collision hygiene.** Turn the silent first-wins skip in `src/type_registry.zig:178-184` into a hard error on unexpected duplicate registration. Fixes a "silent fallback" antipattern. Small standalone commit.
5. **Phase 3 once the registry fix is in.** The two-rule contract/implementation event location check fires during shape-checking. Needs Phase 2 (multi-file modules exist), Phase 2.1 (loader sees both files — DONE), and the registry fix (no silent masking).
6. **Phase 4 last.** Tooling benefits from earlier phases being settled; the tool's output needs to compile correctly under the new rules.

Each phase ships as its own commit (or PR-shaped unit). Don't bundle them. The regression suite proves each phase independently.

---

## Open questions to resolve in implementation

1. **Single-variant auto-resolution.** Phase 1, above. Decide YES unless implementation reveals otherwise.
2. **File-extension list: hardcoded vs pattern.** Phase 2. Recommend hardcoded list initially; revisit if the host language ecosystem grows fast.
3. **Module-name derivation when multiple files share a basename.** If `foo.k`, `foo.kz`, `foo.kjs` all exist in the same directory, the module is `foo` and all three contribute. Confirm in implementation; should be the default behavior after Phase 2.

---

## Design rationale provenance

This plan came out of a design conversation on 2026-05-21 between Lars (language designer) and Claude (implementing co-author). The conversation also produced the blog post `/blog/ai-first-bordering-on-ai-native`, which is shipped and stands as the public framing of why these moves matter. The plan here is the private engineering counterpart to that post: same design principles, focused on implementation.

Key conversational anchors, in case future-me needs to reconstruct:

- The "AI-first, bordering on AI-native" frame motivates these moves because they push more of Koru's identity into structural choices (file layout, mandatory variants) and out of conventions (Zig as the implicit default).
- The "branches are equal" principle from this repo's CLAUDE.md ("there is no happy path") extends one level down to "variants are equal" — Zig is one variant of many. (Originally framed as "hosts are equal" — see the naming note at the top of this file for why that was reworded.)
- The partial-program tenet (declared events without implementations compile fine if uncalled) makes the multi-file split and the parseable-but-unresolvable variant rule both ergonomic to migrate into.
