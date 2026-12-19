# C in Koru

## Call a C implementation alongside other variants

A tor supplies the argument names, their order, and the return type.
Write the body of a C function in a `|c` proc. Compile the program with
the default Zig target and select the implementation at the call site.

```koru
import std/io

pub tor twice { value: i32 } -> i32
proc twice|zig { return value * 2; }
proc twice|c { return value * 2; }
proc twice|lean { value * 2 }

twice|c(value: 21): result |> std/io:print.ln("{{result:d}}")
```

Save the example as `input.k` in an empty directory. With Lean 4.25.0
and CompCert 3.18 installed, both runs below print 42.

```sh
koruc input.k
./a.out
koruc input.k --lang=c
"${KORU_CC_ORACLE:-ccomp}" -O -fstruct-passing output_emitted.c -o standalone
./standalone
```

The linked build generates a C function with the prototype
`int32_t koru_c_twice(int32_t value)` and links its object into the
executable. It uses `cc` by default. Set `KORU_CC_ORACLE` to a compiler
executable such as CompCert's `ccomp` to select it explicitly. The compiler
must target the host ABI. Each generated source lives under
`.zig-cache/koru-c/`. Only wrappers for the current program are compiled.

The linked ABI accepts fixed-width signed and unsigned integers through
64 bits, f32 and f64. Use C identifiers for parameters. The result must
be a scalar return or one terminal branch with one scalar field. A C
return cannot select among multiple exits. `koruc --check` diagnoses
unsupported contracts with KORU218. The actual build checks C syntax.
C arithmetic still follows C rules, including the limits of signed
arithmetic. Keep comparisons within defined input domains.

[8230](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8230_c_variant_sweep/input.k)
compares C, Lean, LLVM and MLIR against Zig for inputs 0 through 499.
[8232](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8232_c_variant_test_clone/input.k)
calls C with a real producer and again with a substituted producer under
`test`. The latter requires running the linked Zig tests. The regression
hook does that. These comparisons check behavior on the tested inputs.
They do not prove the C body correct.

## Emit an entire program as C

Use `--lang=c` to write `output_emitted.c`. This is a separate operation
from linking a variant into a Zig program. The standalone target supports
a sequential subset. Arbitrary Zig proc bodies cannot be translated to C.

From the compiler root after `zig build`, with CompCert 3.18 available:

```sh
set -eu
export PATH="$PWD/zig-out/bin:$PATH"
export KORU_STDLIB="$PWD/koru_std"
work=$(mktemp -d)
cp tests/regression/400_RUNTIME_FEATURES/400_237_c_counted_loop/{input.k,expected.txt} "$work/"
cd "$work"
koruc input.k --lang=c
"${KORU_CC_ORACLE:-ccomp}" -O -fstruct-passing output_emitted.c -o program
./program > actual.txt
diff -u expected.txt actual.txt
```

CompCert compiles the generated source. Its guarantees do not establish
that Koru's lowering preserves semantics. Compare the result against a
second implementation and an independent expectation.

A `.kc` companion can supply an implementation for standalone C when
the signature cannot cross the linked scalar ABI. For instance,
[230_050](../tests/regression/200_COMPILER_FEATURES/230_CODEGEN/230_050_effect_inline_cross_target/input.k)
uses an effect handler and a slice. The Zig build uses its Zig body.
An explicit linked call to the unsupported C implementation fails.
Inline `|c` variants still require a scalar signature in Zig builds.

## Run the CompCert checks

Use CompCert 3.18 for the host ABI. With `ccomp` on PATH, run the whole
selection or pass the usual regression filters.

```sh
./run_regression.sh --compcert
./run_regression.sh --compcert 400_243 2105_ 690_394
```

Set `KORU_CC_ORACLE` to the absolute path of `ccomp` if needed. The runner
checks its version before starting. `KORU_COMPCERT=on` also enables the
check for `run_single_test.sh`. The normal suite and the JS/C# checks
remain independent. Two existing smoke tests (400_237 and 690_390) can
also build C with the system compiler in an ordinary run.

Add `c` to a regression's `LANGUAGES` to include it. Each case must pass
its Zig baseline. The runner then asks Koru to generate the C backend
inputs for the same entry and flags. The compiled backend can be reused
when its build inputs match. The runner always executes it and bypasses
the test result cache.

* For `MUST_RUN` with `expected.txt`, the runner compiles the fresh
  `output_emitted.c` twice at the same path with `-O -fstruct-passing`
  and the host flags below. The binaries must match byte for byte.
  It runs the program with the same `ARGS` and `STDIN` as Zig, requires
  exit zero and compares combined stdout and stderr byte for byte with
  both `actual.txt` and `expected.txt`.
* For a refusal, put one diagnostic substring in `C_REFUSES`. The C
  path must produce a Koru diagnostic containing that text and leave
  no C artifact. The Zig baseline may itself be an expected error.

On Darwin arm64 the runner adds `-fno-inline-functions-called-once`.
With CompCert 3.18 and plain `-O`, the matrix programs 690_127 and
690_129 faulted on this host. In 690_127 the prologue of `main` subtracted
`0x458` from the stack pointer and stored through it before the last
eight-byte adjustment. Both programs ran correctly with that inlining
option disabled. On other Darwin hosts there is no extra flag. Elsewhere
the runner uses `-Wl,-s` to strip temporary filenames from the binary.

Inspect `compile_c.err`, `ccomp.err`, `actual.c.txt` and `TARGETS.json`
in the failing test directory. These checks establish agreement on the
selected cases. CompCert's guarantee begins with the emitted C program.

The C target uses `float` for `f32` and `double` for `f64`. In
[690_394](../tests/regression/600_STDLIB/690_STORE/690_394_f32_store_rounding/input.k),
adding 1 to 2²⁴ rounds back to 2²⁴ in the accumulator. The final sum
must be 1. Widening storage to double changes that sum to 2. The C path
also checks for proven narrowing in `std/store:stored` even without
`std/witness:enforce`, since C would accept that conversion implicitly.

## Compare numeric write decisions before emission

Import `std/witness` and add `std/witness:enforce { }` at the top level.
For numeric writes through `std/store:stored`, the transform records the
destination, source and conversion verdict on the lowered invocation.
The analysis pass reads those marks before the C or Zig emitter runs.
It reports a provable narrowing as KORU219. Under `[strict]` it also
rejects a literal that rounds and a deferred numeric verdict.

This check covers i32, i64, f32 and f64 store columns. It does not prove
arbitrary expressions or the correctness of the backend. For example,
0.125 is exactly representable as f32 and 0.1 rounds.

The [write regression](../tests/regression/600_STDLIB/690_STORE/690_390_numeric_write_witness/input.k)
uses the source and both expected outputs from 144138c7b's 690_378.
That number already belongs to another test on this branch. The post
hook compares the entire witness report across the two targets before
running the C executable. Run it and the strict refusal together with
`./run_regression.sh --no-rebuild 690_390 690_391`.

## Generate a comparison from the declaration

RULED: `test.property.equivalent { twice }` takes one local tor name.
The standard library implements the existing declaration as a transform.
This is the same selection syntax used in koru-testing. Unsupported
selections fail at compilation instead of producing zero comparisons.

With `import std/testing`, mark each proc in the example above `[pure]`
and add `test.property.equivalent { twice }`. The transform selects the
explicit Zig reference and every declared Lean, C, LLVM and MLIR peer.
It checks each against Zig at 0, 1, 2, 127, 128, 254 and 255. The current
selector accepts one local tor with one i32 argument and an i32 return.

Run `./run_regression.sh --no-rebuild 8234_` for the five-way example.
Its [test hook](../tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8234_derived_variant_sweep/post.sh)
runs the generated Zig test with the linked objects, then substitutes
a C object that disagrees only at 128. Both checks are required to pass
the regression. Running the ordinary executable alone skips the test.
