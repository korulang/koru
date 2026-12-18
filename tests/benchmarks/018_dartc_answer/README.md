# 018 — dartc bench answer

Answer to `medz/dartc`'s `bench/README.md` (commit `4b318e2e`): the same four
small programs, the same three metrics (binary size, peak RSS, median-of-6
time), the same machine, one more column — **Koru**.

`program.dart` in each subdir is the verbatim Dart source from dartc's bench.
`input.k` is the faithful Koru port — same algorithm, naive spelling, no
hand-tuning (per `skills/koru-benchmarking`: the `.k` stays naive).

## Result — macOS arm64, Apple Silicon, 2026-12-05

| Program | Compiler | Size | Peak RSS | Time |
| --- | --- | ---: | ---: | ---: |
| sum | koru | 0.05 MiB | 1.36 MiB | 7.85 ms |
| sum | dartc | 0.17 MiB | 1.56 MiB | 10.59 ms |
| sum | sdk | 5.47 MiB | 13.77 MiB | 35.16 ms |
| record_sum | koru | 0.05 MiB | 1.39 MiB | 72.91 ms |
| record_sum | dartc | 0.17 MiB | 6.02 MiB | 40.88 ms |
| record_sum | sdk | 5.47 MiB | 13.69 MiB | 37.18 ms |
| sieve | koru | 0.05 MiB | 31.89 MiB | 144.58 ms |
| sieve | dartc | 0.13 MiB | 35.78 MiB | 174.79 ms |
| sieve | sdk | 5.47 MiB | 81.67 MiB | 190.40 ms |
| trees | koru | 0.05 MiB | 5.44 MiB | 10.67 ms |
| trees | dartc | 0.11 MiB | 23.70 MiB | 98.60 ms |
| trees | sdk | 5.47 MiB | 53.97 MiB | 63.74 ms |

dartc v0.6.0 (`dartc-macos_arm64` release binary), Dart SDK stable
(`dartsdk-macos-arm64-release`), `koruc -O ReleaseFast`. Every binary's stdout
was oracle-checked byte-identical against the SDK build before timing.

## Port notes — what is and isn't the same program

- **sum** — identical arithmetic (`((v*31) & 0x7fffffff + i) & 0x7fffffff`,
  4M iterations, argv[1]=37 → `1504830629`). Koru's `capture` cell is the
  mutable-local analog.
- **record_sum** — Dart allocates a `(a,b)` record per call through a
  function pointer. Koru mints a payload-only `std/tree:node(Pair)` per
  iteration — a real heap alloc, fold, dispose. Heavier primitive than a
  Dart record; Koru **loses** time here (72.9 vs 40.9 ms) — reported as
  measured.
- **sieve** — Dart allocates `List.filled(4M+1, false)` and
  `Uint8List(4M+1)` fresh per call, naive `j += i` marking. Koru allocates
  a `std/grid:pool` per call: i64 column (word-per-cell ≈ Dart's tagged
  bool list, 32 MiB) and u8 column (byte sieve, 4 MiB). Same mark set,
  same fresh-allocation-per-call shape.
- **trees** — recursive `make(depth)` minting `*Node`, recursive `count`,
  `kept = make(16)` live throughout, depths 4/8/12/16 × `1<<(20-depth)`
  counts. Koru has no GC: `std/tree:dispose(t)` after each count is the
  reclamation Dart leaves to the collector. Koru wins time by ~6–9× —
  `mint` is a raw Zig `create`, `count` a tight recursion, no GC and no
  dispatch layer.

## Not portable — stated, not faked

- `dart_style` / `markdown`: real package CLI workloads. Koru is not a Dart
  compiler; there is no honest port. dartc's published numbers for those
  stand on their own.
- dartc's `List<bool>` element representation is inferred (word-per-cell
  pool chosen to match its ~35 MiB RSS footprint); the algorithm — the
  thing being timed — is identical either way.

## Reproduce

```
DARTC=/path/to/dartc DART=/path/to/dart ./run.sh
```

`run.sh` builds each `input.k` with `koruc -O ReleaseFast` into
`build/<prog>/a.out`, compiles the Dart sources with dartc and the SDK,
then `measure.py` runs the protocol above.
