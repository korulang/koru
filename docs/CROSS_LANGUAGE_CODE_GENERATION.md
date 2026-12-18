# Cross-language code generation in Koru

18 December 2026 · Working document for design review

The review began on `recwar/collapse-land` at `e9a07c12f` with local
changes. The provider implementation and Odin example now live on this
branch. The measurements below record their particular inputs and
tools; checking out the earlier base alone will not reproduce them.

**One Koru flow can invoke Odin, Lean, C, Zig, Bend 2 and F\* in one native
executable.** The same flow can acquire a resource in Odin, lend it to C and
consume it in Zig. Koru knows enough about the calls to reject a flow that
forgets the release.

There is another direction to this. Take one Koru flow, leave the consumer
alone, and generate different programs for Zig, JavaScript and C#. The
interesting question is how much of the program we can keep in common in
both directions. Which decisions belong to the author of an operation?
Which belong to the application, a build, or a tool that wants to test it?

This document follows the working code first. Sections 1–8 describe what
exists and the limits of the evidence. Sections 9–12 propose how to extend
it. The [multi-variant plan](MULTI_VARIANT_PLAN.md) retains the earlier
decisions about file layout and selection. The [differential testing
guide](DIFFERENTIAL_TESTING.md) covers the broader testing machinery.

## 1. Start with the running program

The [example](../examples/differential/odin/input.k) has an operation with
one input and one result.

```koru
pub tor invert { value: i32 } -> i32
```

The application limits the input to a byte. Its intended answer is the
complement of that byte. Here are the six implementations used by the run,
excerpted from the same file.

```koru
proc invert|fstar { U.sub 255ul value }
proc invert|bend { (255 - value : U32) }
proc invert|odin { return invert_byte(value) }
proc invert|lean { 255 - value }
proc invert|c { return value ^ 255; }
proc invert|zig { return 255 - value; }
```

The distinction between the signature and the byte domain matters. The
signature admits negative numbers. The unsigned implementations and the
C expression agree with the intended arithmetic on the restricted domain.
The producer enforces that domain before it delivers a sample. A caller
that bypasses the producer would need to uphold the same condition.

The Odin body delegates to an [ordinary Odin function](../examples/differential/odin/pixel.odin).
That detail is central to the design. An Odin author can leave their
function in its original package and use Koru to put a second independent
implementation beside it. The current adapter copies one self-contained
source file. A package with imports and build settings needs more work.

Here is the complete consumer of the sample stream.

```koru
samples()
! sample n |> invert|odin(value: n): o
    |> invert|lean(value: n): l
    |> invert|c(value: n): c
    |> invert|zig(value: n): z
    |> invert|bend(value: n): b
    |> invert|fstar(value: n): f
    |> acquire|odin(source: 1): fd
    |> emit|c(fd, n, o, l, c, z, b, f): written
    |> release(fd): closed
    |> status(written, closed)
| done _ |> _
```

This is a measurement program. It deliberately names implementations
because observing each one is its job. A production consumer can make a
bare call such as `invert(value: n)` and leave the choice to the build.
Those two callers ask different questions about the same operation.

The local executable accepted this replay.

```sh
KORU_REPLAY='[0,128,255]' ./zig-out/bin/koru-invert-six
```

```text
[0,255,255,255,255,255,255]
[128,127,127,127,127,127,127]
[255,0,0,0,0,0,0]
```

The first column is the input. The following columns are Odin, Lean, C,
Zig, Bend and F\*, in that order. Echoing the input lets the harness detect
a dropped, duplicated or reordered observation. The consumer owns no replay
buffer index. The producer reads the list and decides when to deliver each
sample.

### How we know the calls are real

Six copies of the same answer would satisfy the table above. We checked
the link symbols and deliberately changed the wiring in a temporary
build. Bend received 7 and F\* received 9 while the other four received
the live sample. Here is the row for input 128.

```text
[128,127,127,127,127,248,246]
```

The last two columns also held at 248 and 246 as the live input changed.
That test distinguishes two independently wired arguments from a program
that copies the Zig result into every column. A separate fault in the
Odin source changed only its answer at 128. Section 7 follows that failure
all the way back to an Odin-only reproduction.

## 2. Two directions of code generation

| Question | Unit of choice | Concrete example | Result |
|---|---|---|---|
| Where should this Koru program run? | Whole program | Compile the same range and effect body for Zig, JS or C# | A target-specific program per build |
| Which implementation should handle this call? | Operation in a flow | Call Odin and F\* from the same native flow | Two native calls in one executable |
| Which versions should this test observe? | Test over an operation | Generate calls to the primary implementation and its peers | A comparison with explicit observations |

The first two choices are independent in principle. Their combinations
are constrained by actual calling conventions and runtime support. The
six-way demonstration uses a Zig-emitted native application. It establishes
no ability to load those objects into a browser or a managed runtime.

This distinction also fixes an ambiguity in the word *backend*. Emitting a
function that accepts a 32-bit integer is a much smaller undertaking than
implementing Koru flows, effects, data layouts, error handling and startup
for a whole target. A provider can deliver value at the first level. We
should describe exactly which level it supports.

### What is generated, and who wrote the algorithm?

Koru generates the surrounding program, call sites and integration code.
The example author supplied the six bodies. The Odin compiler knows how
to compile Odin. Lean and F\* understand their own definitions. Koru
makes their outputs callable under one operation and gives the consumer
a way to use those calls together.

A different task would be to take one arbitrary Odin body and translate
it into Lean or Bend. None of the six-way tests demonstrates that. The
common source in this example is the contract and the flow. The independent
bodies are exactly what make a disagreement informative.

## 3. Follow one call through the native build

Consider `invert|fstar(value: n)`. At runtime the processor will execute
native arithmetic. During the build, several parts of Koru and the F\*
toolchain contribute to making that possible.

### 3.1 The operation supplies a signature

The [parser](../src/parser.zig#L3893) keeps a proc's path, target, source
and any embedded Koru flows. The declaration of the tor supplies the
names and types used at the call boundary. The body is an expression in
the vocabulary expected by the selected provider. In this case `U` is a
module alias supplied by the F\* adapter.

The Koru parser need not know the semantics of `U.sub`. The F\* compiler
will check the expression where it has its types, imports and refinements.

### 3.2 A declaration connects a name to a tool

The example imports `std/target` and declares three object emitters.
Here is the F\* declaration.

```koru
std/target:target(fstar) { "emitter": "emit-object", "command": ["python3", "./providers.py", "fstar"] }
```

[ProcTargets](../src/emitter_helpers.zig#L44) collects these declarations
across modules. It resolves relative command arguments against the
declaring file's directory. That is what lets a provider travel with a
library. An application should not need to know the location of a
library's helper scripts.

The [target vocabulary](../koru_std/target.kz) and the specific binding
serve different purposes. The vocabulary describes how to ask for an
object. The binding says which executable can supply this one. A command
binding can exist on a machine missing the underlying compiler. Presence
in the catalog and readiness to build must be reported separately.

### 3.3 The emitter prepares a request

[The linked-variant code](../src/emitter_helpers.zig#L18140) derives an
external symbol using the canonical operation name and the full variant
tag. For a command-backed provider it records a JSON object. This is the
shape of the F\* request in the example, with the command paths shortened.

```json
{
  "command": ["python3", "providers.py", "fstar"],
  "symbol": "koru_variant_62d298030aa7fceb_131eadefb38e966",
  "variant": "fstar",
  "params": [{"name": "value", "type": "i32"}],
  "result": "i32",
  "body": "U.sub 255ul value"
}
```

The symbol belongs to this build. Consumers should never spell it.
The command receives the request path and an output object path. The
adapter writes an object defining that symbol under the agreed calling
convention. The JSON travels at build time. There is no JSON exchange
between implementations for a call to `invert`.

### 3.4 A call creates demand

[Call emission](../src/emitter_helpers.zig#L12015) consults the configured
selection for a bare call and records the effective target. The
[request set](../src/emitter_helpers.zig#L147) deduplicates linked
symbols. [Materialization](../koru_std/compiler.materialize-zigbuild.kz#L50)
writes the requested links and object jobs. The [generated build
steps](../src/main.zig#L10974) invoke the commands and add their output
objects to the executable.

In the inspected build, `.zig-cache/koru-objects.jsonl` contained four
jobs. Three supplied inversion functions. The fourth supplied the Odin
file-descriptor acquisition function. Lean and C have their own integration
paths. Zig supplies the ordinary native body. Counting the JSON records
alone would undercount the languages in the executable.

[Regression 8240](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8240_library_variant/post.sh)
has a useful invariant here. A generated test and the bare application
call share one external object. The test then swaps that object for a
faulty one to check that its call actually reaches the requested symbol.

### 3.5 The provider generates a callable definition

The [example provider](../examples/differential/odin/providers.py)
wraps the F\* expression in a checked definition. The actual body from the
request occupies the third line below.

```fstar
module U = FStar.UInt32
let invert (value:U.t{U.v value <= 255}) : y:U.t{U.v y <= 255 /\ U.v y + U.v value == 255} =
  U.sub 255ul value
let roundtrip (x:U.t{U.v x <= 255}) : Lemma (invert (invert x) == x) = ()
```

F\* checks the bounds, complement equation and round trip. Custard then
extracts C for the entry point `Pixel.invert`. The extraction probe produced this
C function.

```c
uint32_t Pixel_invert(uint32_t value) {
  return (255 - value);
}
```

The adapter adds an exported signed 32-bit wrapper with a domain guard.
It compiles this translation unit to an object. The Koru-generated
application calls the wrapper, which can invoke the extracted arithmetic
directly. There is no theorem prover running for each pixel. There is a
real domain check in the wrapper. A benchmark must account for it.

Now compare the C variant. Koru generated this function from the same
tor signature and the body written by the C author.

```c
#include <stdint.h>
int32_t koru_c_invert(int32_t value) {
return value ^ 255;
}
```

These two routes happen to converge on C. They arrive there with different
evidence. One passed through a refinement checker. The other came from
an independently written expression. The machine can call both. The
comparison tells us whether their observations agree.

## 4. What each toolchain contributes

| Implementation | Input supplied by the author | Build path observed in the example | Runtime boundary |
|---|---|---|---|
| Zig | Proc body | Koru emits a Zig handler in the application | Native handler |
| C | C statements | Koru writes a typed C wrapper and compiles it | C symbol |
| Lean | Lean term | Koru writes an exported definition, Lean emits C, Clang builds objects | Exported function, initialization and Lean shared runtime |
| Odin | Call into an existing package | Provider generates a C-calling-convention export and asks Odin for an object | Native exported function |
| Bend 2 | A scalar expression | Bend emits C and the adapter wraps the generated scalar function | Native exported function |
| F\* | A refined arithmetic implementation | F\* checks the module, Custard extracts C, the adapter compiles a wrapper | Native exported function with a byte-domain guard |

### Lean and the cost of a runtime

The [Lean integration](../src/main.zig#L10669) produced this source.

```lean
@[export koru_lean_invert]
def koru_lean_invert (value : Int32) : Int32 := 255 - value
```

The body has two consumers. Lean can prove a theorem about the generated
definition. The native build can compile that definition to C, arrange
module initialization and link it. The proof runner reads the emitted
file, so a change in what Koru generates can change what the prover sees.

The executable inspection showed `libleanshared.dylib` and the system
library. Running with an empty executable search path still produced
answers. That is useful evidence about process boundaries. Packaging this
binary for another machine still requires the shared runtime and a loader
configuration that can find it. A distributable build must record that
requirement alongside the executable.

### Odin and an existing application

[The reusable Odin provider](../examples/differential/odin/odin_object.py) creates a
temporary package with the original source and a generated export. It
asks Odin for an object with no program entry point. The Koru program
owns startup. The original function can also run in a tiny Odin-only
program, which gives us an independent way to reproduce a result.

The useful unit here is a library function. A team could keep its ordinary
Odin test runner and add a Koru comparison to CI for one risky routine.
A disagreement should produce an input the team can take straight back
to its own tools. Requiring that team to move the application into Koru
would lose much of the benefit.

### Bend 2 and the difference between a demo and an interface

The Bend 2.0.5 adapter supplies a tiny `main` so the compiler keeps the
operation reachable. The emitted C contains a scalar function called
`spin_0`. The adapter checks Bend 2.0.5's generated scalar function,
its one-call entry, and the operations inside the function. Its focused
tests run inversion and multiplication with live arguments. They also
reject runtime-backed operations, a second parameter, a changed
argument type and generated heap allocation. The adapter
renames the generated program entry and calls that function with the
live input. The literal 42 in the generated Bend driver is only there to
keep the definition reachable. The distinct-input test in section 1
checks that the live caller controls the answer.

This is the most fragile boundary in the example. A generated function
name is a compiler implementation detail. The adapter assumes a single
straight-line scalar operation that needs neither a heap nor a scheduler.
Checking the generated body cannot establish those properties for arbitrary
Bend programs. Allocating, recursive, parallel and effectful programs
need an appropriate runtime entry. A supported export mechanism, or a
version-specific adapter with explicit rejection tests, is a prerequisite
for offering this generally.

An earlier iteration ran Bend separately and read a complete table.
That approach remains useful as an independent reference. It answers a
different question from calling Bend on each live input. The current
six-way executable performs the latter.

### MLIR and LLVM IR also fit

[Regression 8225](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8225_four_toolchains_one_binary/input.k)
chooses another set of implementations. One operation doubles 21 using
Zig, MLIR, Lean and LLVM IR. I rebuilt it and recorded the output.

```text
zig=42 mlir=42 lean=42 llvm=42
```

The generated MLIR and LLVM files begin with distinct typed functions.

```mlir
func.func @koru_mlir_compute( %value: i32) -> i32 {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}
```

```llvm
define i32 @koru_llvm_compute(i32 %value) {
    %r = mul i32 %value, 2
    ret i32 %r
}
```

The [MLIR build path](../src/main.zig#L10529) lowers dialects, translates
to LLVM IR and compiles the result. The [LLVM path](../src/main.zig#L10819)
already starts at IR. This matters for the scope of the design. The
producer of an implementation could be a person writing a language,
a compiler pass, a library generating specialized IR, or a tool extracting
verified code. They do not all need a new whole-program emitter.

The four-way and six-way runs are separate executables. No combined
eight-way build is claimed here.

## 5. Generate different programs from one Koru flow

[Regression 140_014](../tests/regression/100_MODULE_SYSTEM/140_FILE_LAYOUT/140_014_for_template_cross_target/input.kz)
is small enough to inspect all the way through.

```koru
~import std/control
~import std/io

~for(0..3)
! each _ |> std/io:print("tick\n")
```

I compiled the unchanged input separately with `--lang=zig`, `--lang=js`
and `--lang=cs`. These are the loop headers from those three outputs.

```zig
for (0..3) |__koru_item2| {
```

```js
for (let __koru_item2 = 0; __koru_item2 < 3; __koru_item2++) {
```

```csharp
for (long __koru_item2 = 0; __koru_item2 < 3; __koru_item2++) {
```

Each generated body writes the line at the delivery site. I ran the
native program, the JS file with Node and the C# build with .NET. All
three outputs matched the expected file byte for byte.

```text
tick
tick
tick
```

The shared declaration is in [std/control](../koru_std/control.kz#L82).
The [Zig template](../koru_std/control.for.kz) and [JS and C# templates](../koru_std/control.targets.kz)
supply the traversal. The targets agree about delivery while using their
own loop syntax. The print operation also needs a target implementation.
The fact that one loop works across targets does not establish support
for every operation a consumer could put inside it.

This is an important part of Koru's identity as a language. The
application specifies the effect it receives, the action it takes and
what happens next. Choosing a target changes the implementation of
those relationships. Koru retains the program that gives them meaning.

### Where policy still lives

[Compiler emission](../koru_std/compiler.emission.kz) is itself a Koru
flow. Its `target-of` step chooses an artifact emitter. The current code
names JS, C# and C explicitly and asks the registry which target uses the
Zig emitter. The driver's [target validation](../src/main.zig#L3448)
also contains target-specific decisions. C, Lean, MLIR and LLVM have
special cases for linked functions.

By contrast, the Odin, Bend and F\* example declares commands through the
existing object-provider interface. Adding those three adapters required
no new language-specific dispatch arms in the core for this demonstration.
That is a concrete starting point for moving more policy into libraries.
It does not mean the whole compiler is provider-independent today.

## 6. What crosses a language boundary besides a number?

The second operation in the six-way example is more revealing than
inversion. These signatures are excerpts from the same program.

```koru
pub tor acquire { source: i32 } -> i32<owned!>
pub tor emit { fd: i32<owned>, n: i32, o: i32, l: i32, c: i32, z: i32, b: i32, f: i32 } -> i32
tor release { fd: i32<!owned> } -> i32
```

1. Odin duplicates standard output. The result carries an ownership
   obligation. The duplicate gives each iteration a real resource to close.
2. C borrows the descriptor and prints the row. The borrow leaves the
   obligation with the flow.
3. Zig closes the descriptor. The consumer also checks the write count and
   the close result.

Removing the release from a temporary copy while keeping the rest of the
flow well-formed produced this diagnostic during the control run.

```text
error[KORU030]: Resource 'fd' obligation <owned!> was not discharged
```

At the machine boundary the descriptor is an integer. At the Koru boundary
it participates in a protocol that spans three implementations. The
program can fail a check that no individual foreign function sees in full.

There is a trust boundary. A C body could secretly close the borrowed
descriptor. A release implementation could return success without closing
anything. The flow checker can account for the contracts it sees. Foreign
bodies need independent tests, instrumentation or proofs if we want to
establish that they honor those contracts. This example also uses POSIX
descriptors and a test-only exit path on failure. General library bindings
need explicit error behavior.

## 7. What the binary lets us test

### An incorrect Odin answer

The [six-way runner](../examples/differential/odin/odin.py) generates
1,024 pseudorandom byte inputs followed by a complete sweep of 256 values.
It passes the sequence into the executable and checks the input echoed by
each row, its position, the number of columns, and agreement across all
six results. The [replay code](../scripts/differential.py) repeats the
run from reset before treating a difference as reproducible.

In the control run the harness altered a temporary copy of the Odin source
to return 126 at input 128. The reducer isolated this observation.

| Input | Odin | Lean | C | Zig | Bend | F\* |
|---:|---:|---:|---:|---:|---:|---:|
| 128 | **126** | 127 | 127 | 127 | 127 | 127 |

Five implementations agreeing is a useful lead. It cannot decide which
answer is correct by majority vote. Three additional checks answer
different questions.

- The original arithmetic requirement says the result plus 128 must equal
  255. That identifies 127 as the intended answer.
- An independent Odin process linked only the altered source and its own
  driver. It also returned 126. The discrepancy survives removal of the
  Koru-generated caller and the other five implementations.
- The optional F\* observation check built a lemma from that recorded row.
  It rejected the equality between the specified answer and 126.

A useful report to an Odin maintainer can therefore contain a single
input, the original function call, the expected result and a standalone
reproduction. The maintainer need not adopt Koru to act on it.

For stateful failures the reducer also tries prefixes and event deletions.
It preserves the observed difference and checks replay stability. A trace
that changes across resets is inconclusive. A reduced trace can still
have a shorter equivalent outside the deletions explored.

### Four different claims about correctness

| Evidence | What it establishes | What remains outside it |
|---|---|---|
| Object links and a call returns | This artifact can be called in this process | Whether its answer is right |
| All 256 inversion cases agree | Agreement for every byte in the tested executions | Other integers, different environments and hidden effects |
| Lean proves the emitted definition computes the complement | The theorem for the generated Lean term under the stated bounds | Correctness of code extraction, linking and the foreign implementations |
| F\* accepts the 256 recorded Odin answers | The supplied observations satisfy the checked equalities | A universal proof of the Odin source or its future behavior |

A further distinction matters when reading the runner. Building the F\*
implementation already requires F\* verification and extraction. The
`--fstar` option adds the observation check. Omitting it does not make
F\* optional for the six-way build.

### Where the ordinary test library already participates

[The equivalence transform](../koru_std/testing.equivalent.kz) accepts one
local tor name, finds runnable implementations, checks purity declarations,
requires the primary implementation and at least one peer, then generates
explicit comparisons. Its current signature is one `i32` in and one
`i32` out. It samples 0, 1, 2, 127, 128, 254 and 255.

[Regression 8234](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8234_derived_variant_sweep/input.k)
contains Zig, Lean, C, LLVM and MLIR bodies. This line asks for the comparison.

```koru
test.property.equivalent { twice }
```

The [control](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8234_derived_variant_sweep/post.sh)
substitutes a C object that lies at 128. This catches a test generator
that compares the selected implementation to itself. The seven generated
cases, the external replay runner and a proof are complementary tools.
They already exist at different levels of the system.

### A larger example with two genuinely different computations

[Channel compositing](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8229_composite_channels/input.k)
has three byte inputs. Color and alpha describe the foreground. The
background is opaque. The output is a single rounded color channel.

```koru
pub tor composite { color: i32, alpha: i32, background: i32 } -> i32
proc composite|zig {
    const biased = color * alpha + (255 - alpha) * background + 128;
    return (biased + (biased >> 8)) >> 8;
}
proc composite|lean {
    (color * alpha + (255 - alpha) * background + 127) / 255
}
```

Here the implementations differ in both the rounding constant and the
operations used for division. Koru generates the calls and supplies the
same triple to each. The checker reconstructs the enumeration index from
all three input components. A missed slice of the cube could otherwise
produce perfect agreement on an incomplete run.

The fresh execution printed `16777216 channel triples matched`. The
[companion check](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8229_composite_channels/post.sh)
also passed against the freshly emitted Lean file. It connects the emitted
definition to the [channel specification](../examples/differential/composite.lean)
and checks the arithmetic identity used by the shift implementation.
The check inspects the axioms used by the theorems. It does not parse
the Zig source into a proof of the generated machine code.

This is a good pattern for adopting an optimization. Keep the readable
mathematical definition available as a reference. Generate a test that
exercises the optimized path. Let a production build select only what it
needs. The developer reading a call to `composite` should not have to
know the derivation of the shift identity.

## 8. What stays in Koru when implementations change

### A consumer can be independent of the language and the traversal

In the six-way program, the producer reads and validates a byte list.
The consumer receives `n`. It has no buffer, cursor or length to keep in
sync. That removes an opportunity for a consumer indexing error. The
producer still has to validate the input and obey the delivery contract.

A separate measurement in the adjacent `koru-benchmarks` repository
helps explain why this matters for code generation. In
`suites/iteration-models/koru-opaque/producer-split.k`, an operation
delivers even integers and the consumer returns a value to the producer.

```koru
pub tor evens { n: usize }
! item i64 -> i64
| done i64
```

The consumer's contribution to the arithmetic is `! item v -> v * 3`.
The direct comparison, `fms-range.k`, places the multiplication in
the fold itself. In this checkout the original split source triggers
KORU054 for explicitly discarding an optional terminal. I removed that
one arm in a temporary copy. The benchmark repository was left intact.

Both ReleaseFast binaries produced 75000015000000 on the default invocation.
For that invocation the split producer also considers one extra odd number,
which contributes nothing. On the M2 Pro the main optimized loop in both
binaries had the same four instructions, apart from branch addresses.

```asm
add   x26, x11, x26
add   x11, x11, #6
subs  x10, x10, #2
b.ne  loop
```

The generated Zig for the split program still contains a handler call.
The optimized loop contains no call. Inspecting the two stages separately
matters. Crediting the Koru emitter with every final machine optimization
would hide the contribution of the host compiler. Looking only at the
generated call would miss the outcome just as badly.

### What this example cannot tell us

The range example has no foreign call in its inner loop. An object built
by a separate compiler can block inlining and hide alias information.
An optimizer may see an external function with a pointer argument and no
way to infer which bytes it reads or changes. A domain check that is
free inside a fused computation can reappear at the external boundary.

For a real image routine, one call per pixel and one call per row can
have radically different costs. The provider should be able to expose a
bulk entry point when a contract justifies it. Changing the grouping of
calls requires attention to failure order, visible effects and whether
the implementation retains references.

[The pairwise regression](../tests/regression/300_ADVANCED_FEATURES/390_KERNEL/390_042_pairwise_symmetric/input.k)
illustrates the precision required. The generated loops choose `i < j`.
The two endpoints in a single pair are distinct. Consecutive pairs
can still share an endpoint. That first fact supports local reasoning
about aliases. It does not license parallel writes across all pairs.
Likewise, ownership of a descriptor says nothing about overlap between
two unrelated memory ranges.

The way to pursue performance is to carry the facts that are actually
available across each boundary. Measure ordinary source first. Keep
parallel execution, precomputed tables, rewritten algorithms and
hand-specialized versions in separately identified comparisons. A
ReleaseFast build without a trap cannot, by itself, establish a proof
that an access is in bounds.

## 9. Which decisions belong to the build?

The existing variant module already interprets its own inputs. Its
[compile-time operation](../koru_std/build.kz#L100) receives invocation
metadata, source and the program. It checks build flags, validates the
named tor and registers a selection under the canonical path. The
registry is shared with call emission.

[Regression 8241](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8241_selection_identity/input.k)
makes the difference observable. In the same source, an ordinary call
and a forced reference call receive 41. Changing only the build flag
gave these results in this session.

| Configuration | Ordinary `ping` | Explicit `ping\|zig` |
|---|---:|---:|
| `--build=fast` | 141 | 42 |
| `--build=slow` | 42 | 42 |

The word `fast` has no inherent optimization semantics here. A matching
configuration selects `zig[alt]`, which deliberately adds 100. The
mismatch is the test. It establishes which implementation the ordinary
call reached without relying on a timing difference.

This suggests three independent responsibilities for the toolchain.

1. **Whole-program target.** Preserve `--lang` as the user's choice of
   artifact. The default native route uses Zig. A provider that emits one
   function has not thereby acquired startup, linking and target support.
2. **Implementation selection.** Let the existing variant mechanism choose
   the body for each ordinary call. Preserve the qualifier when selecting
   and forming an external symbol. The base tag can identify the provider.
3. **Comparison.** Let a test request several concrete implementations
   and record which ones actually ran. The test must keep the reference
   stable even when the production selection changes.

A useful acceptance case is to change the production selection from
Zig to Odin while keeping the same generated comparison. If both
comparison arms silently follow the new selection, the test loses its
reference. A deliberately faulty object should still expose that mistake.

### Where discovery and requirements meet

An [existing library fixture](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8240_library_variant/lib/index.k)
already packages a native object command and a scoped Rust compiler
requirement. Its application imports the library and calls the operation.
The dependency command can report Rust while excluding another idle
compiler. That is a closer model for reusable Odin support than copying
the demonstration's Python scripts into each application.

The current [dependency command](../koru_std/deps.command.kz#L268) calls
[needsVariant](../src/emitter_helpers.zig#L278) before generated tests
have expanded. That helper recognizes primary and configured selections,
explicit calls, and the particular equivalence transform. The native
linker gets its request set later from actual generated calls. A new
transform could generate a valid call that the earlier query failed to
anticipate.

The design question is how a tool that knows it will generate calls can
communicate that fact once. A useful first experiment is to have the
equivalence transform expose its participant selection to both dependency
inspection and test generation. Compare the predicted participants with
the generated calls and the final object list. Keep verification-only
tools separate from runtime links. This needs a concrete case before we
introduce a new graph or another selection language.

## 10. What we still need to design

These are proposals for discussion. Each starts from a limitation that
the examples expose. None requires a new spelling in consumer code.

### A. What does a provider promise?

The current object request is a useful minimum. It carries a symbol,
parameter names and types, the result and a body. Start by stating the
limits of one provider in a form the build and inspection tools can
both use. An Odin provider for the current example could answer the
following questions.

| Question from Koru | Honest answer for the current spike |
|---|---|
| Can you produce a whole application? | Only a native object is implemented here. |
| Which calls can you accept? | Named `i32` arguments and one `i32` result, using a C calling convention. |
| What else do you read? | A self-contained Odin source file in package `pixel` and the adapter. |
| Which tools do you use? | Python and the Odin compiler. The application also needs a native linker. |
| What platform have you demonstrated? | A native macOS arm64 build using POSIX facilities. |
| Who owns the returned descriptor? | The Koru operation declares the obligation. The Odin body must actually deliver an owned descriptor. |
| Can your implementation be used as a formal proof? | It supplies executable observations. Proofs in this example come from other tools. |

Two bindings might use the same compiler while supporting different
operations. The provider should own reusable calling-convention and
toolchain knowledge. The package binding should own the actual function
name, package sources, domain and any operation-specific proof.

For example, `U.sub 255ul value` and the theorem that its result plus the
input is 255 belong to inversion. Putting that theorem in a generic F\*
provider would make every future F\* operation an inversion problem.
Likewise, an Odin provider should know how to export a function without
knowing the name `pixel` or the fact that an application duplicates
standard output.

### B. What authorizes a provider to run?

Two policies remain plausible. An explicit import can make the provider
visible. A configured library collection could also discover a provider
by convention when a variant is requested. Neither policy needs the
parser to know the name Odin.

My recommendation for the first reusable implementation is to exercise
the existing imported-library path. Once that works, try discovery on
the same fixture. Both paths should resolve to the same binding, source
location and tool requirements. The project must be able to explain which
library supplied an executable command, particularly if two imports claim
the same name.

Inspection, checking availability, installing a compiler, compiling a
body and running the resulting application are separate actions. An
inspection command should be able to describe the provider without
executing its object generator. A missing executable should be reported
with the selected operation and the requirement that names it. Use the
existing dependency installer where a supported package is declared.
The six-way example currently relies on local tools. It does not provision
an Odin, Bend or F\* installation automatically.

A useful diagnostic would tell the developer that the production build
selected `pixel:invert|odin`, which library supplied the binding, which
executable could not be found and which dependency command can resolve
it. A process-spawn error alone loses most of the information Koru
already had at the call site.

### C. How much meaning can cross the ABI?

Start with operations whose observable behavior is well defined. Expand
one boundary at a time. Each additional shape needs an example that
would fail under a plausible wrong translation.

| Next shape | Agreement required | Discriminating test |
|---|---|---|
| Several scalars | Width, signedness, argument order and overflow | Pass unequal operands to a noncommutative operation and swap two in a control |
| Borrowed byte range | Length unit, lifetime, read permission and empty representation | Include interior zero bytes, an empty range and a final byte at the exact boundary |
| Source and destination | Overlap rules, mutability and alignment | Compare disjoint, identical and partly overlapping ranges wherever permitted |
| Owned result | Allocator identity, release operation and failure cleanup | Fail after acquisition and count the real releases |
| Multiple exits | Stable tag and payload layout for every terminal | Force each exit, including failures carrying data |
| Repeated effects | Ordering, suspension, resumption and early stop | Stop on the third delivery and check that the fourth effect never happens |
| Runtime-backed result | Initialization, thread rules, rooting and teardown | Call repeatedly and across permitted threads under the runtime's own checks |

[Regression 8231](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8231_c_variant_multi_branch_refuses/input.k)
and [8233](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8233_c_variant_scalar_refuses/input.k)
illustrate why the restrictions are useful. A scalar cannot encode the
choice of two terminal branches by accident. A string carries information
that a single integer does not. Giving either one a representation is a
design decision with consequences for every participating compiler.

A good next case after inversion is a borrowed byte range with a scalar
result. It introduces real memory and lengths while keeping ownership of
the backing allocation on one side. A checksum that depends on position
and includes zero bytes will catch accidental C-string termination and
many length mistakes. Pick the semantics and the negative controls before
writing the adapter.

### D. How do we know which artifact we tested?

The build should retain enough evidence to reconstruct a comparison.
For a package-backed implementation this includes the selected operation
and variant, source files, provider identity, compiler version, target,
flags, linked runtime and the resulting artifact. A change to the
external package must invalidate a cached object even when the Koru body
still says `return invert_byte(value)`.

The in-place cache test changed only `pixel.odin` and observed 127, then
126 at input 128, then 127 after restoring it. This exposed a defect in
top-level `./` object commands. The compiler resolved library paths to
absolute paths but left top-level file arguments relative. Zig treated
the relative argument as an ordinary string, so the compiled object
stayed stale. The compiler now anchors those arguments to the declaring
directory. The six-way runner still uses fresh directories.

A second test should package two operations with similar short names in
different modules. The command-backed path uses canonical names when
forming symbols. Existing linked integrations have their own naming
rules. Verify collisions and initialization order before promising that
large imported packages compose as readily as one scalar function.

## 11. A small sequence of builds that would settle the design

The first deliverable has **one existing Odin function, one independent
Bend reference, two consumers and one reusable provider**. Run
`python3 examples/differential/odin/variants.py` to check the imported
provider, selection, dependencies, generated comparison and a second
Odin package with reversed operands. Keep the six-way example as an
integration check.

### Build 1 · An ordinary application

Import a library that contributes an Odin object provider and its scoped
tool requirement. Give the application one ordinary call to `invert`.
Select Zig in one build and Odin in another. In a control fixture give
the two bodies different answers. Inspect the emitted call and the linked
symbol as well as the result. Restore the intended common answers for
the real comparison.

Run once without an Odin executable on the search path. The Zig build
should work. The Odin build should identify the missing tool before
trying to run the adapter. A provider that supplies an explicit absolute
tool path needs a separate missing-path control.

### Build 2 · A comparison from the same library

Request Odin and Bend for the same inputs without changing the production
call. The current generated equivalence transform expects a primary
reference. Establish a three-way comparison first if that is the available
surface. A test requesting precisely Odin and Bend, independent of the
primary reference, is a separate capability to design and verify.

Inject the failure at 128. Report the selected implementations, values,
seed and reduced input. Reproduce it in standalone Odin. Run the same
case after changing the production selection. A production choice must
not silently change the identity of a comparison arm.

### Build 3 · A second application

Use the same Odin provider against another operation in another package.
Use subtraction or another operation sensitive to argument order. There
should be no copied adapter, no dependency on the original application's
directory, and no mention of the new function in the compiler. If a
second package requires editing the provider's arithmetic or hardcoded
imports, the first extraction was incomplete.

### Build 4 · Add evidence without changing the application

Introduce a Lean definition or an F\* specification. State whether
the request is to compile a callable body, prove a property, check a
recorded trace, or some combination. Inspect which tools ran and which
runtime dependencies reached the production artifact. A proof-only
request should be able to finish without adding a runtime dependency
to an unrelated executable.

### Build 5 · Exercise the language's own implementation

Apply the same inspection questions to Zig. Which choice made it the
primary application emitter? Which operations used qualified Zig bodies?
Which uses of Zig belong to building Koru itself? Repeat with JS and C#
as primary targets on fixtures they support.

Keep the existing emitters while separating those answers. Only then
decide how much target policy to move into libraries and whether a default
language import is the right mechanism. This preserves the ability to
generate whole programs while we learn from the cheaper object providers.

### What counts as completion

For each build, check the expected result and a control that could expose
incorrect wiring. Check missing tools, failed compilation, generated
source, linked objects, runtime behavior and replay separately. Record
the compiler tree, local changes and tool versions. Run the full Koru
ceremony before signing off a compiler change, and inspect every regression
against its baseline. The focused runs in this document are evidence for
the individual cases only.

## 12. Reproduction and reading order

### Run the six-way example

Use a trusted checkout with a built `zig-out/bin/koruc`, Zig, Python 3,
a POSIX C toolchain, Odin, Lean 4.25.0 through elan, Bend 2.0.5 and an F\*
installation that supports Custard C extraction. The runner accepts
absolute paths through `KORUC`, `ODIN`, `BEND` and `FSTAR`. It uses
`fstar.exe` as the default F\* executable name. The observed local
installation needed explicit paths for Odin and F\*.

With those tools configured, run the following command from the Koru repository root.

```sh
python3 examples/differential/odin/odin.py --controls --fstar
```

The command builds in temporary directories. It checks the emitted Lean
definition, compares observations, checks the F\* lemmas and exercises
intentional failures. Read the process exit status together with the
control messages. The intentional failures are expected only when the
specific diagnostic or mismatch is observed.

To retain the generated source and native artifact for inspection, build
a copy in a new directory. Set any tool overrides to absolute paths first.

```sh
root=$PWD
work=$(mktemp -d)
cp examples/differential/odin/input.k examples/differential/odin/pixel.odin \
   examples/differential/odin/odin_object.py examples/differential/odin/libc.odin \
   examples/differential/odin/providers.py "$work/"
(
    set -e
    cd "$work"
    export KORU_STDLIB="$root/koru_std" KORU_PATH="$root"
    "$root/zig-out/bin/koruc" input.k
    KORU_REPLAY='[0,128,255]' ./a.out
    cat .zig-cache/koru-links
    cat .zig-cache/koru-objects.jsonl
    cat koru_lean_invert.lean
)
printf 'Artifacts in %s\n' "$work"
```

The directory printed by the command retains the build products. The Python providers
create their own temporary directories for intermediate C and Odin files.
On macOS, inspect the final artifact with `nm "$work/a.out"` and
`otool -L "$work/a.out"`. The first shows symbols and the second lists
dynamic dependencies. Neither can establish that the observed execution
took a particular path. Use the distinct-input and faulty-object controls
for that question.

### Revisit the evidence in source order

| Start here | Question to keep in mind |
|---|---|
| [Six-language application](../examples/differential/odin/input.k) | Which decisions are common to all six calls? |
| [Odin package](../examples/differential/odin/pixel.odin) and [runner](../examples/differential/odin/odin.py) | What can the original maintainer reproduce without Koru? |
| [F\* and Bend adapters](../examples/differential/odin/providers.py) | Which parts belong to the language and which belong to inversion? |
| [Build selection](../koru_std/build.kz) and [target declarations](../koru_std/target.kz) | Where does the build learn what an implementation means? |
| [Object planning](../src/emitter_helpers.zig) and [build commands](../src/main.zig#L10974) | Which declared bodies actually yield external objects? |
| [Generated comparisons](../koru_std/testing.equivalent.kz) and [replay](../scripts/differential.py) | Which failure would each test detect or miss? |
| [Target-specific control templates](../koru_std/control.targets.kz) | How does one consumer become different executable programs? |
| [Channel compositing](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8229_composite_channels/input.k) | Where does a proof end and an execution check begin? |

The design review can start with a single question. **What would an Odin
maintainer have to write a second time to compare another function with
Bend?** The operation, package binding, input domain and expected behavior
will change. The machinery that discovers tools, generates calls, links
objects, replays observations and reports disagreements should be reusable.
That is the boundary worth testing next.
