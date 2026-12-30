# Tracker timelines

30 December 2026 · Design note · Koru `main` at `29772833c658f9b7a28d6ed5b3ead6335838ee72` plus local edits

A timeline can organize ordinary code at compile time. Read across a row to see
what happens together, or down one column to see how a value changes.
A flow can use the ordered actions alone. A preview can scrub the values
alone. Only a consumer that advances through time needs to decide which
actions it crossed.

## One entrance

**Sketch throughout.** The following declarations, tracker notation,
diagnostics and lowering are proposals. The example extends the
[temporal plan](temporal.md) with a live opacity target and two actions at
one instant.

```text
std/proto:f64(Opacity)
std/proto(Position) {
    x: f64
    y: f64
}
std/proto(Character) {
    pos: Position
    opacity: Opacity
    visible: bool
}

tracker entrance on Character (peak: Opacity) {
    ms    pos.x linear    opacity linear    visible step    actions
      0           -100                 0    true            begin
    200             10                 .    .               .
    350              0              peak    .               settled, announce
    800              .                 .    false           hide
}
```

Bind the four names to ordinary flows for the same character. Let
`begin` clear a ready flag, `settled` set it, `announce` report its
current value and `hide` finish the entrance. The flag belongs to the
caller. The Proto supplies field identity and types. The consumer supplies
a writable destination if it wants to apply values.

For a flow that only needs the sequence, expand the action column in
source order into calls and continuations. With immediate completion the
trace is **begin → settled → announce(true) → hide**, even without a clock.
A timed caller can instead resume at offsets 350 and 800 ms from entry.
Keep each call's arguments, branches and obligations visible to ordinary
checking. Reordering the two calls at 350 changes the report to false.

## Read keys by column

A dot contributes no key and no call. Compile two x segments, one opacity
segment and two visibility steps. At 200 ms x reaches 10 and starts its
return. Opacity is still on the segment from 0 to 350. At 275 ms x is 5.
Hold the last keyed value after its endpoint. Leave `pos.y` untouched
throughout, even if its initial value is 73.

For linear opacity multiply the current peak by elapsed milliseconds
divided by 350, clamping progress to [0, 1]. Read peak on each sample.
Run these samples in order, with no actions or writes.

| ms | peak | x | opacity | visible |
| ---: | ---: | ---: | ---: | :--- |
| 0 | 1 | −100 | 0 | true |
| 200 | 1 | 10 | 4/7 | true |
| 200 | 0.5 | 10 | 2/7 | true |
| 800 | 1 | 0 | 1 | false |
| 175 | 1 | −3.75 | 1/2 | true |

The repeated position catches caching by time alone. The backward seek
catches a sampler that depends on prior visits. A filter with history
would need an explicit replay or checkpoint policy.

## Cross markers separately

For forward playback, deliver the zero marker once on entry, then visit
markers in **(previous, current]**, breaking ties by source order. For this
example apply the sampled fields at each crossed instant before its calls,
then sample the destination if needed. A jump from 0 to 800 must let
`announce` see the character still visible at 350 and `hide` see false at
800. Applying only the final pose before all calls fails that check.

After entry, advancing directly to 800 and advancing through 350, 350,
800 must both deliver **settled → announce(true) → hide**. Seeking to
800 delivers nothing. If playback resumes there, use 800 as its new
origin for crossings. Scrubbing alone cannot reconstruct the ready flag.

## Compile the projection

1. Accept a library block as [Source](../src/ast.zig#L708). Keep each
   cell's offset relative to the captured text and map it back to the
   original file before splitting columns. Preserve row and action order.
   [Ontology](../koru_std/ontology.kz#L265) parses a body and checks names
   against the program. Its [negative case](../tests/regression/400_RUNTIME_FEATURES/490_ONTOLOGY/490_004_ontology_transition_branch_undeclared/input.k)
   names `timeout` where only `ok` and `error` exist. Its refusal uses the
   flow location. A tracker needs finer locations.
2. Resolve paths against [Proto](../koru_std/proto.kz#L130) before choosing
   storage. [Store expansion](../koru_std/store.new.kz#L152) preserves
   placements. The [nested list case](../tests/regression/600_STDLIB/668_NESTED/668_001_nested_compound_accepts_and_runs/input.k)
   spells the leaf `pos_x` and passes health through a named `Health`
   parameter. Keep the source path and nominal type through validation.
3. Lower selected segments and calls to ordinary program nodes.
   [SiteResult](../src/ast.zig#L357) allows replacement and appended items.
   [320_050](../tests/regression/300_ADVANCED_FEATURES/320_STDLIB/320_050_transform_impl_pattern/input.kz)
   redirects an invocation to `sample-impl` and retains its continuations.

**Diagnostic sketches.** Underline `pos.z` in the header and list x and y.
Reject `linear` on visible at the mode token because the leaf is Boolean.
At 350 reject a Distance key where Opacity is expected, even if both use f64.
Check any declared refinements, retaining checks for dynamic values where
needed. Flag a misspelled `anounce` at the second action and suggest
`announce`. Check its arguments against the resolved flow signature. Keep both source locations
when two keys conflict on the same path at one time.

**Generated-code targets.** Discard spacing, dots, path lookup and action
name lookup at compile time. For the sequence alone expect direct calls,
no key table, interpolation, timer or player. For opacity alone expect
clamped arithmetic on position and peak, no other tracks, callbacks or
cursor. Forward playback adds boundary tests and ordered calls. The
caller can pass both endpoints. Independent activations need their own
history wherever delivery depends on it.

## Evidence and open decisions

I inspected the linked sources and regression inputs. The existing local
Zig output for the nested list contains Proto comments and a `pos_x`
field. Its [expected output](../tests/regression/600_STDLIB/668_NESTED/668_001_nested_compound_accepts_and_runs/expected.txt)
is `player 98.5`. I did not regenerate it, run tests or measure costs.
The tracker results above are hand-worked expectations.

The [temporal decisions](../todo/todo.temporal.kz) remain open. Check
whether a library transform can preserve cell locations through formatting
and generated calls. Compare emitted code with handwritten equivalents
using runtime inputs. Decide how to obtain historical inputs across a
jump, and specify reverse traversal, wrap and cancellation between tied
actions before relying on playback for effect delivery.
