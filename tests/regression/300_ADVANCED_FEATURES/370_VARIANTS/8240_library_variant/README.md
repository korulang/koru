# A variant supplied by an imported library

[The consumer](input.k) calls `twice(value: 21)`. The build selects
`native[fast]` for that tor. The result is 42. The same program asks
`test.property.equivalent { twice }` to compare the primary Zig body with
the qualified Zig and native bodies. The unknown body stays unresolved.

[The library](lib/index.k) declares the base tag with
`std/target:target(native)`. Its `emit-object` command runs for requested
implementations. The tag and qualifier reach the compiler together.
`./` arguments resolve relative to the declaration. The build passes
arguments directly, with two extra paths at the end.

1. A JSON request supplies `symbol`, `variant`, `params` (name and type),
   `result`, and the verbatim proc `body`.
2. The command writes a relocatable object exporting that symbol with
   the tor's C calling convention. The [example compiler](lib/native.py)
   uses Python 3 and rustc for a Rust expression over i32. It assumes a
   native build and a scalar return. The provider owns type translation
   and any runtime linkage.

The command is executable build code. Import providers you trust.
`std/deps:requires.system` scopes the Rust package to the base tag using
`"variant": "native"`. Checking availability and installing missing
packages are separate commands. From this directory, with koruc on PATH,
use `koruc input.k glance --app`, `koruc input.k deps`, and, if needed,
`koruc input.k deps install`.

Run `./run_regression.sh --no-rebuild 8240 8241` from the repository root
after building koruc. [The control](post.sh) replaces only the Rust
object and checks that the generated comparison detects a disagreement
at 128. [The companion test](../8241_selection_identity/input.k) gives
the selected body and the reference different results. It also declares
an unavailable compiler and invalid C source that the build must leave idle.
