---
type: belief
id: frag-self-tail-lowering-is-per-emission-path
provenance: 2026-12-07 — kopium bench tau-agent.k (law-zero consumer) failed zig emission with 2x unused while loop label at drain-injected-guides/drain; pre/post-fix emission diff isolated the void-chain simple-step walk
ts: 2026-12-07
---

# Self-tail lowering is per-emission-path — detection is global, lowering is not

`flowContainsSelfTailForward` walks the whole continuation tree and, finding
one self-tail-forwarder anywhere, wraps the handler in
`__koru_self_loop: while (true)`. The lowering that justifies the wrap —
reassign the `var` inputs and `continue :__koru_self_loop` — is NOT global:
each emission path that can carry a self-call must run
`continuationIsSelfTailForwarder` itself and route to `emitSelfTailReentry`.

The 320_150 arc closed believing the checkpoints were complete: the arm-step
site in the return-switch walk, and `emitContinuationBody`'s. Kopium's drain
loops (tau-agent.k `drain-injected-guides`, `drain`) falsified that — a
self-call nested as a sequential chain step behind a plain tor invocation
(`| some text |> observe(text) |> self()`) walks the void-chain simple-step
path in `emitSubflowContinuationsWithDepth`, which carried no checkpoint,
emitted the raw nested `handler()` call, and Zig rejected the emit: unused
while loop label.

Two corollaries:

- Any new emission walk added without the checkpoint reopens the hole. The
  wrap decision is tree-wide; the emit is path-local. They cannot be made to
  agree by construction in one place — agreement is a per-path discipline.
- A repro whose preceding step is a template invocation (print.ln) is no
  repro at all: the template bail routes through `emitContinuationBody`,
  which always had the checkpoint, and the pin passes on the broken compiler.
  The pinning shape needs a PLAIN tor invocation as the preceding step
  (320_197).

Pinned by 320_CONTROL_FLOW/320_197; consumer verification is kopium
bench/tau-agent.k compiling end-to-end.
