---
type: belief
id: frag-rive-cli-watermark-freezes-headless-oracles
provenance: temporal/rive-hsm leg — nested_vm_sync oracle diverged on shared-trigger refire until rive-cpp was instrumented; traced to File::attachWatermark + Watermark::advance wall-clock budget
ts: 2026-12-30
---

# A CLI-built .riv silently freezes every timed transition under a headless oracle

`File::artboardNamed` calls `attachWatermark` whenever the file manifest
carries a watermark — and every file the `rive` CLI emits does (the
NuRiveWordmark/Brandmark artboards). While the watermark plays,
`StateMachineInstance::advanceAndApply` routes the whole frame to
`Watermark::advance` and re-enters itself with `0.0f`, so host machines
advance with zero elapsed. State searches still run (that is why
zero-duration transitions and trigger fires appear to work), but any
transition with `duration != 0` can never finish mixing: the layer sits
in `isTransitioning()` forever, `transitioning-block` marks every later
view-model change searched, and pending fires expire unseen. The
watermark's own clock is budgeted against wall time
(`m_wallSeconds + tolerance - m_elapsedSeconds`), so a fast command
stream — the normal shape of a replay oracle — contributes ~0 per call
and the pre-roll effectively never ends.

The observed signature is a refire that never lands: first fire takes,
every subsequent fire is swallowed, mixes pinned at 0.00. It looks
exactly like a change-window or listener-baseline bug in the state
machine and is none of those.

The belief: **any headless rive-cpp oracle must call
`instance->watermark(nullptr)` after `artboardNamed` before comparing
machine semantics.** The watermark is a host playback pre-roll, not
part of the .riv's machine semantics; releasing it is the alignment,
not a cheat. Flat fixtures authored in the Rive editor carry no
manifest watermark, which is why single-machine oracles stayed green
while the first CLI-captured nested fixture diverged. Verify with an
instrumented `elapsedSeconds` print at `NestedArtboard::advanceComponent`
before theorizing about baselines — the zero arrives one frame above
the machine, not inside it.
