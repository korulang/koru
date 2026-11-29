---
type: belief
id: frag-emitted-provenance-needs-a-reader
provenance: toolchain-gaps #1 — the >>> markers shipped unconditionally with zero consumers until materialize-remap landed 2026-11-29
ts: 2026-11-29
---

# Emitted provenance is write-only until something reads it (belief)

The emitter has written `// >>> FLOW/BRANCH/PROC` source markers into every
`output_emitted.zig` for an unknown span of time — unconditional, consumers
included — and nothing anywhere parsed them. Two independent consumers hit
the same wall within two weeks: emitted-Zig diagnostics naming
`output_emitted.zig:LINE:COL` with no path back to `.kz`, each resolving it
by hand-reading generated code.

The gap was never emission. It was the missing read path — and it stayed
invisible precisely because the markers *looked* like the fix. A breadcrumb
only a human who goes looking can use is not provenance; it is decoration
that happens to contain the right bytes.

## What follows

- **Before claiming a provenance mechanism exists, find its reader.** Grep
  for the consumer, not the producer. "The compiler emits source spans"
  is false until a diagnostic actually resolves through them.
- **Emit-half-shipped-early is not gap-closed.** The markers were correct,
  complete, and useless. Half a mechanism can sit in the tree for months
  reading as done.
- **The cheapest reader is often a stderr post-pass.** Zig has no `#line`
  equivalent, so post-processing the child's diagnostics against markers
  already in the file is the whole mechanism — no emitter change, no new
  format. Check what the child already prints before designing a channel.
- **Pins on passthrough diagnostics must not be satisfiable by the
  unmodified output.** `EXPECT=BACKEND_COMPILE_ERROR` bare marker
  green-lights ANY non-KORU backend error — a feature pin carrying it is
  advisory-only. The pin needs a substring only the new behavior emits.

## Open

Granularity ceiling: markers are decl/branch-level. Expression codegen
(`codegen_utils.zig`) threads no locations, so intra-flow errors land on
the enclosing flow, not the statement. Whether per-statement markers are
worth the emitted-file size is unmeasured — the decl-level mapping already
collapsed the consumer hunt from "read generated code" to "read one decl".
