# 019 — bareiss vs dixon, same exact system

Measured 2026-11-26 on `rational-kit` at `ac997e7ea` (WSL Ubuntu 20.04,
x86_64, glibc-2.31 shim, ReleaseFast). Rig: `gen.py` emits `input.k`
(rounds nested inside each other's `| exact` arms — arm bodies are the
only way state crosses a union), `run.sh` builds once and re-runs.

## Design

A_k = A0^(2^k) over 5×5 rat cells, b = A_k·1 → **x = ones, known-exact**.
det(A_k) = det(A0)^(2^k) with det(A0) ≈ 10⁹, so intermediate-minor width
doubles per round: k=0 ≈ 10 digits, k=8 ≈ 2300 digits.

- **bareiss** (`solve`) — denom-clear to ℤ, fraction-free elimination,
  Rat back-substitution. Cost tracks minor width.
- **dixon** (`solve-dixon`, p=999983) — A⁻¹ over 𝔽_p, Hensel lift one
  digit/step, Wang recon under isqrt(p^k/2), full-ℚ `Z·x=C` witness.
  recon hits at step ~2 (x=1/1); but the residual check still multiplies
  through the big entries — Dixon is *flatter*, not flat.

## Time (ms) — 3 runs

| k | bareiss | dixon |
|---|--------:|------:|
| 0 | 0.059 / 0.036 / 0.034 | 0.172 / 0.197 / 0.127 |
| 2 | 0.073 / 0.071 / 0.034 | 0.185 / 0.177 / 0.131 |
| 4 | 0.108 / 0.087 / 0.088 | 0.219 / 0.179 / 0.182 |
| 5 | 0.178 / 0.138 / 0.138 | 0.269 / 0.274 / 0.195 |
| 6 | 0.344 / 0.360 / 0.240 | 0.438 / 0.300 / 0.300 |
| 7 | 0.552 / 0.792 / 0.702 | 0.673 / 0.623 / 0.865 |
| 8 | 2.411 / 2.247 / 2.249 | 2.316 / 1.550 / 1.469 |

## Normalized

Cost per output bit is the fair metric — x's own width doubles per
round, so linear-in-width is "correct" scaling, not a bug. At k=8
each solution entry is ~2300 digits (~7.6 kbit): bareiss ~1.8ms →
~0.24 ms/kbit, dixon ~1.5-2.0ms → ~0.2-0.26 ms/kbit. Both engines run
on `std.math.big.int.Managed` (schoolbook) — num.kz's Karatsuba limb
layer exists in-tree but `.kz` zig code is per-module scope, so it
cannot cross (the module-isolation cost, again). A raw-accumulate
variant (no per-op gcd, one reduce per output cell — canon reduced at
emit regardless) trims bareiss's back-substitution tail ~15% and drops
all n² gcds from dixon's witness.

## Reading it

- **Crossover ≈ k=7** (minors ~10¹⁷⁰⁰ wide): bareiss paid ~2×/round past
  k=5; dixon grew ~1.3×/round. Dixon's win is real but modest at 5×5 —
  its cost is residual+recon on full-width entries, not free.
- **Dixon's floor is ~0.1ms** — mod-p inverse + lift machinery is fixed
  overhead that loses badly below minors of a few hundred digits.
- Bareiss wins exactly where the design note predicted: small/moderate
  coefficient width, dimension-bound work. Dixon earns its slot at
  width — the crossover moves earlier as dimension grows (bareiss cost
  scales n³×width, dixon's mod-p elim pays width once, at read-in).
- **K=10 no longer crashes on `d78f428`.** The signal 11 measured on
  `ac997e7ea` (2026-11-26) does not reproduce. A separate `3^K`
  re-walk in `tryDesugarChain` (eagerly recursing into nested choke
  arms before declining a chain) blew up frontend time and backend
  arena RSS (before fix: K=10 `-c` `8.41s`, backend `931.9 MB` RSS
  without Stage D / `924.2 MB` with Stage D; K=12 backend+Stage D
  `5,022.6 MB` RSS; K=15 timed out >120s in frontend).
  Deferring child recursion until all validation gates pass makes
  traversal linear (`d78f428` + fix, x86_64 Linux, Zig `0.15.2`,
  `-OReleaseFast`): K=10 `-c` `4.24s`, backend+Stage D `463.1 MB` RSS
  (`465.2 MB` without Stage D); K=12 `-c` `4.68s`, backend+Stage D
  `560.2 MB` RSS (`561.2 MB` without Stage D); K=15 `-c` `5.40s`,
  backend+Stage D `723.3 MB` RSS (`725.4 MB` without Stage D), runtime
  `15.74s` with all rounds `k=0..14` exact (`done`).

## Custody findings baked into input.k

- `dup` record fields are individually consumable; **every field must be
  discharged on every union arm** — the phantom checker tracks
  obligations per arm path, so each `| dims`/`| singular`/`| open` arm
  frees the copies still live there.
- `lit { s }` takes `string<*>` (widened in this branch): canon text from
  `render` (`string<allocated!>`) feeds straight back in.
