---
type: belief
id: frag-pump-spawn-is-a-resident-and-channels-cross-threads
provenance: app-channel session 2026-12-02 — pump:spawn transform + live two-pump run
ts: 2026-12-02
tags: [pump, spawn, channel, threads, app]
---

# A spawned pump is a resident, and channels already cross threads

`std/pump:spawn(name)` registers a declared pump as a concurrent
resident: it emits the same `__pump_run_<name>` driver `run` does, plus
`__pump_spawn_<name>` — `Thread.spawn` around the run event handler
under an empty `__H`, then `detach`. The call returns at registration;
pump fate is process-level this rung. `run` and `spawn` share the `ran`
marker — one driver per pump, either spelling. Site arms are refused:
there is no thread for a `| drained` to land on.

The belief this settles: **the threads↔pump bridge is real, not
documented.** A channel send from a spawned thread's pump reaches a
consumer on another pump's poll loop with the receiver fully idle —
the channel's wait interest wakes the foreign `poll()`. Measured in
`orisha/examples/app-channel` (ticker pump spawned, `tick` notes
consumed on the `app` pump every 2s, zero HTTP traffic; `fd=16` HTTP
note interleaved between ticks). This is the substrate `std/app`
composes: components on separate pumps, channels as the fabric, one
process one fate.

Open: spawned drivers always union-wait (no `! idle` arm — `__H` is
empty by construction); per-component restart policy and the `app`
decl itself are unbuilt; `orisha/pump:run` still requires exactly one
open pump at its site, so multi-pump programs order lifecycle
sequentially (drive one before opening the next).
