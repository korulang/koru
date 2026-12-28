# 020_levenshtein — results

bddicken/languages `levenshtein` benchmark: all-pairs Levenshtein over
`levenshtein-words.txt` (71 words, 2485 pairs), correctness oracle =
sum of all pairwise distances = **554324** (matches `check-output.sh`).

Machine: Apple M2 Pro, `-OReleaseFast`, 10 s measured / 2 s warmup per
run, CSV protocol `mean,stddev,min,max,runs,sum`. All rows verified
sum = 554324.

## Numbers (this session, same machine, interleaved-ish runs)

| implementation | algorithm | mean ms | min ms | passes |
|---|---|---|---|---|
| Koru `input.kz` (spec) | Wagner-Fischer, 2-row pool grid | ~84.7 | ~73.4 | ~118 |
| Koru `input-myers.kz` | Myers bit-parallel (m≤64) + WF fallback | ~48.1 | ~45.4 | ~208 |
| zig reference (`zig/run`) | Wagner-Fischer | 50.83 | 47.1 | 197 |
| c reference (`c/run`) | Wagner-Fischer | 52.55 | 49.8 | 191 |
| rust reference (`rust/target/release/run`) | Wagner-Fischer | 52.27 | 48.9 | 192 |

References built from `/tmp/languages` (bddicken/languages checkout)
this session; earlier same-session numbers were zig 49.8 / c 50.7 —
run-to-run noise on this machine is ±5%.

## Reading

- **Spec path (WF): Koru is ~1.65× the native references.** The DP is
  the same algorithm with the same O(min(m,n)) space; the gap is
  codegen residue — per-write `__grid_write` event calls and i64/usize
  casts that LLVM mostly but not fully folds. `[unsafe(bounds)]` on
  the pool was the single biggest lever found (143 → 81 ms): the
  bounds-check `@panic` edge blocks vectorisation, matching 697_008.
- **Myers variant: Koru is ~5% FASTER than the fastest reference**
  (48.1 vs 50.8 zig) while doing strictly less work — 95% of pairs take
  the bit-parallel path. The five-`stored`-blocks-per-char encoding of
  the Myers recurrence compiles to essentially the same machine code a
  hand-written scalar Myers would.
- The spec mandates Wagner-Fischer, so `input.kz` is the comparable
  entry; `input-myers.kz` answers "how far off are we from the LLVM-IR
  gist" — not far at all on the m≤64 path.

## What the LLVM-IR gist actually is

`julia-script/levenshtein.ll` is **Myers bit-parallel**, not
Wagner-Fischer: a 64-bit HP/MV vector pair per 64 pattern positions,
Eq masks built per call, AVX-512 `pternlog` for the recurrence, plus a
multi-word "stripe" path (`many`) for long patterns and heuristic
short-circuits (subsequence check, repeated-byte `run`). Our word path
is the scalar single-word Myers (Hyyrö formulation); we did not port
the stripe path — the 120 pairs with both strings >64 chars still run
WF and hold ~64% of the DP cell work.

## Comparison audit (checked against the reference sources)

- **Pair enumeration identical**: all impls do unique pairs i<j over
  the same 71 words → 2485 pairs, same oracle sum.
- **Allocation shape identical**: zig's `levenshtein` allocates two
  rows per `distance` call from a run-long arena; ours does
  `pool-alloc`/`pool-free` per call. C mallocs its result array once.
  Nobody reuses DP rows across calls — the spec's "reuse arrays" means
  reuse *within* a call (two rows, not m×n).
- **Two small asymmetries, both against Koru**: (a) our `distances`
  sums the 2485 distances *inside* the timed region; the references
  return the list and sum outside (~µs, negligible but noted);
  (b) `pool-alloc` is a real malloc/free vs zig's arena bump-pointer.
  Neither explains the 1.65× WF gap; if anything the honest gap is a
  touch smaller.
- **Word access inside timed region**: ours goes through zig-backed
  `words-at`/`words-len` list calls per pair; references index their
  word arrays directly — same shape, ours pays a call boundary.

## Headroom left

- Multi-word Myers (`many` path) for m>64 would attack the 64%-of-cells
  remainder; in Koru's call-free-expression world that means a grid
  cell per stripe word plus carry chains — real work, unclear payoff
  vs the WF remainder.
- WF codegen residue (grid-write events, casts) is a compiler-side
  question, not a benchmark one.

## Files

- `input.kz` — spec Wagner-Fischer benchmark (the board entry)
- `input-myers.kz` — hybrid Myers+WF variant (`SRC=input-myers.kz ./run.sh`)
- `run.sh` — build+run driver (`./run.sh [runs] [mode] [run_ms] [warmup_ms]`)
- `levenshtein-words.txt` — benchmark input (from bddicken/languages)
- `NOTES.md` — language defects/friction found while writing this
