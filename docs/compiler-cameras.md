# Compiler cameras

30 December 2026 · Koru `main` at `29772833c658f9b7a28d6ed5b3ead6335838ee72` with local edits

A camera is a perspective the observer navigates. Select the second
`delta()` in [685_002](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/input.kz#L6).
Where does it keep its previous reading? Step through elaboration, inspect
the generated storage, then step back to the same call. Switch from a
clock view to an optimizer’s view without losing the selection. Moving to
the adjacent call is a separate choice.

## What the tree supplies

| Mechanism | What it establishes |
| --- | --- |
| [Site addresses](../src/site_hash.zig#L145) | Each tree gets hierarchical addresses from paths and ordinals. Prefixes support navigation. A changed spelling can change the address. A surviving prefix identifies a neighborhood. |
| [Camera command](../koru_std/camera.kz#L50) | `koruc input.kz camera` lists entry flows. An address shows ancestors, focus and children. The command rejects drift and ambiguous selections. Appending `transform` runs the transform pass on a clone and lists calls sharing the original file, line and column. |
| [Explainers](../koru_std/explain.kz) | Modules report typed properties and human notes. JSON includes [witness addresses](../koru_std/explain.wit.kz) as `key$at` and omits notes. Plain explain reads source. A named explainer can request a copy prepared through analysis and test generation. |
| [Trellis](../koru_std/trellis.kz#L220) | Path rules can affect compilation. `enforce` stops on a violation. [`check`](../koru_std/trellis.kz#L398) rewrites dispatch to select a branch, as in [680_003](../tests/regression/600_STDLIB/680_TRELLIS/680_003_trellis_check_categorize/input.k). |
| [Coordinator](../koru_std/compiler.kz#L865) | The default pipeline passes six contexts to [interactive mode](../koru_std/inter.kz). [Elaboration](../koru_std/compiler.kz#L967) resolves scopes and desugars chains before transforms. The camera’s isolated replay skips that preparation. |
| [430_010](../tests/regression/400_RUNTIME_FEATURES/430_COORDINATION/430_010_ast_dump_stages/input.k) | Overrides call the defaults and dump the AST after elaboration and successful analysis. [The assertions](../tests/regression/400_RUNTIME_FEATURES/430_COORDINATION/430_010_ast_dump_stages/post.sh) check headers and braces in `backend.err`. Following an individual call still needs a test. |

## Proposed division of responsibility

Keep the source selection while changing stage or perspective. Record
what each pass did while it ran. A pass can expand one site into several,
combine several origins or remove a call. Show those links in both
directions when known. With position alone, show candidates and mark
shared locations ambiguous. Zero matches means no indexed call there.
Claim removal only with evidence from the pass.

Let a third-party library author supply expertise about a caller’s code.
For example, a clock specialist could identify a read whose history
multiple entities share. Publish the producer, rule, stage, source
witnesses, generated sites, attribution and typed facts separately from
the explanation. Omni could use the module’s [identity profile](../koru_std/identity.kz)
for its name, icon and accent, and let it depict history as a clock trace.
Keep the owner visible when names coincide. A terminal or CI job can use
the same evidence without rendering the trace.

The consumer chooses which findings to request and which fail CI.
A simulation might reject shared history where a frame counter accepts
it. Inspecting either leaves the target unchanged. Applying a suggested
rewrite requires a separate explicit action and a fresh check. A future
C camera could follow a call into C and show ownership evidence. Mapping
C origins and rewriting C are separate open projects.

## Small experiment to run

1. Pin `b` once. Compare the isolated replay with the coordinator’s
   [pre- and post-transform dumps](../koru_std/compiler.kz#L1745), then use
   the two boundaries from 430_010. Expect `delta` bound to `b` before
   transformation and [`delta.impl`](../koru_std/temporal.kz#L27) with its own
   thread-local `previous` afterward. Follow it back to line 6. Selecting
   the first matching spelling would land on `a` at line 5.
2. Repeat with `c` on line 9. Its print shares its location. Given only
   that position and both calls, expect two candidates and no individual
   attribution. Require a pass link before singling one out.
3. Compare emitted target code with observation off and on. Expect
   identical bytes and the same [clock replay](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/post.sh)
   row `16 21 27` where `a` yields 21 and `b` yields 27. Feed the same
   ambiguity finding to advisory and strict CI jobs. Expect a warning
   and a failure respectively, with no change to the program.

**Verification.** I inspected the sources and assertions. Existing local
685_002 artifacts show the shared coordinates in `program.ast.json` and
separate inline storage declarations in `output_emitted.zig`. I did not
regenerate them or run the experiment. Stage correspondence, read-only
behavior, Omni rendering and CI integration remain unverified.
