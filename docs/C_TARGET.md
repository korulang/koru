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
