---
type: belief
id: frag-a-variant-becomes-a-requirement-when-selected
provenance: cross-language variant work, 2026-12-18; imported Odin provider, default Zig and fast Odin builds, and the six-language comparison
ts: 2026-12-18
tags: [koru, variants, imports, providers, dependencies]
---

# A variant becomes a requirement when selected

A name after `|` identifies a possible implementation. Its presence in a
source file does not require its emitter, compiler, or object file. This lets
an imported library carry implementations that the current build cannot run.
The build may still inspect their declarations.

Selection changes the obligation. A reachable call or an explicit comparison
requests a particular implementation, and an imported provider declaration
gives that tag an emitter and, when necessary, a command that produces an
object. The full tag identifies the implementation; its base identifies the
provider. `zig[alt]` therefore remains distinct from `zig` without inventing
a second Zig emitter. An unknown selected implementation must produce a
diagnostic. Substituting the primary implementation would make selection
meaningless.

The provider is toolchain policy, not Koru syntax. The object plan records
what generated calls actually request, so an idle Odin alternative does not
create an Odin job. An explicit comparison can request several implementations
and put them in one binary. A selected object job activates the matching
variant-scoped system requirement. Its availability check runs before the
generated build invokes the object's adapter, and a missing tool is named with
the selected variant and the `deps` route. An idle declaration never runs its
check. Installation remains an explicit dependency action; a provider's
presence does not authorize installing its tools.

Proof and execution remain different claims. Lean or F* can establish a
property of their own definitions; differential execution checks whether the
objects linked into the binary agree on the recorded inputs.
