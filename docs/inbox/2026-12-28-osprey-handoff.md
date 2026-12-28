# Osprey handoff · 28 December 2026

Koru main `87543e15e` and koru-benchmarks main `3bc8ab5`, both dirty. **Work is uncommitted.** The measured snapshots include local changes. At handoff, the three compiler files matched the benchmark hashes.

## Where we stopped

All six ideas have working rules for specific program shapes in [loop_reduction.zig](../../src/loop_reduction.zig). See [optimization regressions](../../tests/regression/200_COMPILER_FEATURES/270_OPTIMIZATIONS/) 270_035–040 for modular products, integer square-root sums, digit sums, Collatz halving runs, finite string scoring and segmented sums. Josephus and threshold loops are 033–034. Also preserve the changes in `src/codegen_utils.zig` and `src/emitter_helpers.zig`.

Both boards passed 355/355 entries. Geomeans cover 22 shared kernels, include hoisting and exclude the separate sieve. The segmented scan was a standalone diagnostic.

| Whole-process geomean | Best Koru | Serial Koru | Best C |
|---|---:|---:|---:|
| [M2 Pro](../../../koru-benchmarks/results/manual/osprey-local-20261228-six/README.md) | 2.957 ms | 5.541 ms | 13.427 ms |
| [Hetzner Linux](../../../koru-benchmarks/results/manual/osprey-hetzner-20261228/README.md) | 2.832 ms | 6.709 ms | 18.920 ms |

Linux serial fell 43% from 11.768 ms. With yesterday’s entry list, best Koru reached 3.036 ms. Expert primes was added and listops source changed. [Alternating runs](../../../koru-benchmarks/results/manual/osprey-hetzner-20261228/interleaved.tsv) favored Koru over best C on 20 kernels. Ackermann and primes were unresolved. Tak reversed against Bend with run order. Server deletion verified.

## Tomorrow

Consider digit sum as the first case study. Compare idiomatic Koru with C or Blood, show the generated constant for the fixed range, then show why a mismatched radix must refuse the shortcut. The December 23 draft remains a working surface. Compiler diagnostics as a teaching tool are another open thread. Lean and differential testing are deferred.

Last checks passed 43 targeted regressions, 10 loop tests and 482 Zig tests with 12 skipped. The full regression suite hasn’t run since the final change.
