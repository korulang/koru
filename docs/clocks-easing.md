# Scalar clocks and a reactive 50 ms ramp

30 December 2026 · Koru `main` at `29772833c658f9b7a28d6ed5b3ead6335838ee72` plus local edits

**Decision.** Let the caller choose when to sample. Read the system clock for
local observations. Accept explicit positions for simulation, devices and
seeking. Keep easing a pure transformation of progress so a live target can
change while the clock stands still.

## Clock vocabulary and evidence

An instant locates a point in one clock domain. Subtract two such instants
to get a duration. An interval also specifies which endpoints count. A
deadline is an instant, a period is the duration between scheduled boundaries.
Keep [Unix seconds](../koru_std/clock.kz) separate from both
[process-relative time](../koru_std/time.kz#L40) and
[`std/temporal:now()`](../koru_std/temporal.kz#L7), which reads `std.time.Instant`
as `u64` nanoseconds from an unspecified origin.

**Local history.** [685_002](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/input.kz)
reads the clock three times in one flow (`current`, then deltas A and B)
and visits C separately. The [delta transform](../koru_std/temporal.kz#L27)
emits one thread-local previous reading per site. It saves each new reading
and subtracts the old one with saturation. Initializing to `maxInt(u64)`
makes the first delta zero even when timestamp zero is valid. A backward
read returns zero and becomes the next baseline. Skipping a site leaves it
untouched. Recursion and entities sharing a site on one thread share history.

Override the system clock **from the test side**. The [replay](../tests/regression/600_STDLIB/685_TEMPORAL/685_002_delta_sites/post.sh)
checks live first zeros, then replaces just the clock body in a temporary
copy of emitted Zig with per-thread squared ticks. C sees 0 then 49.
A sees 4 then 25 and B sees 9 then 36, so the second line from their flow
is `16 21 27`. A worker repeats the fresh trace. Both threads independently
reach `64 56 64`. Moving the override before emission remains open.

**Exact rates.** Frequency counts cycles per second. One period at 44,100 Hz
is exactly 1/44,100 s. Preserve the numerator's meaning for samples, frames
or tokens. [Phase and advance](../koru_std/temporal.kz#L90) divide
`ticks × rate + prior remainder` by the source ticks per second. Add the
quotient to whole cycles and retain the remainder over that denominator.
Absolute phase starts from zero. Never round each period to nanoseconds.

[685_001](../tests/regression/600_STDLIB/685_TEMPORAL/685_001_exact_clock_and_bucket/input.kz)
takes 1, 1 and 118 ticks at 120 Hz. At 44,100 samples/s the first position
is 367 + 60/120, then 735, then 44,100. Spans alternate 367 and 368.
The [assertions](../tests/regression/600_STDLIB/685_TEMPORAL/685_001_exact_clock_and_bucket/post.sh)
compare strides 1, 7, 31 and 120 against absolute boundaries. Switching to
48,000 for tick two gives 767 + 60/120. The same caller threads a
[bucket](../koru_std/temporal.kz#L143) through every request. Three admissions
at zero empty it. At two tokens/s a fourth waits 500 ms. A denial at 250 ms
keeps half a token and waits 250 ms. Of two requests at 500 ms only one wins.

**API direction.** Use scalar inputs and named Tor results, as in
[`std/signal:saw`](../koru_std/signal.kz#L771) returning phase and sample.
Keep whole cycles separate from wrapped phase. Today's `Frequency`,
`Duration` and `Phase` wrappers carry the arithmetic. Swapping duration
and frequency must currently produce two KORU030 mismatches. Before retiring
wrappers, decide where to check roles and clock identity. Equal denominators
alone cannot distinguish independent transports.

**Local verbs to try.** At visits 0, 9, 31 and 40 ms, site-relative
`elapsed()` should give 0, 9, 31, 40 ms. A 10 ms `every()` anchored at zero
has 0, 0, 3, 1 newly due periods. Resetting the deadline to 41 misses 40.
Count versus Boolean remains open.

## First implementation slice

Start with a failing Koru regression under [685_TEMPORAL](../tests/regression/600_STDLIB/685_TEMPORAL/).
Pass runtime position in ns and a live peak. From origin zero compute
`p = clamp(position_ns / 50_000_000, 0, 1)` using fractional division.
Try named scalar Tors for linear weight `p` and quadratic ease-in `p²`.
Sample `start + (target − start) × weight` with start zero in this order.

| Position (ms) | Peak | Linear | Quadratic |
| ---: | ---: | ---: | ---: |
| 0 | 8 | 0 | 0 |
| 25 | 8 | 4 | 2 |
| 25 | 4 | 2 | 1 |
| 50 | 8 | 8 | 8 |
| 75 | 8 | 8 | 8 |
| 12.5 | 8 | 2 | 0.5 |

The repeated position detects caching by time alone. The final seek detects
a forward-only cursor. Unlike [smooth](../koru_std/signal.kz#L83), which
returns the previous value at zero elapsed time, sampling needs no history.

- Reverse the linear 0→8 ramp at 25 ms. Start the return at the sampled 4,
  expect 2 halfway back and 0 at the end.
- Clamp progress only. For 0→8, test an overshooting weight of 1.25 and an
  elastic weight of −0.25. Expect 10 and −2.
- Compare each optimized path with handwritten arithmetic on identical
  runtime inputs. Check outputs first, then record target, optimization
  mode, remaining calls, storage, allocations and time per sample. Consume
  both outputs to prevent elimination. Equivalent cost is unmeasured.

**Open.** Can [signal](../koru_std/signal.kz#L5) specialize and reuse both
curves without filter state, or should they live in `std/easing`? Decide
from this comparison. Defer tracker syntax, marker delivery and scheduling.

**Verification.** I inspected the linked sources, both regression callers
and post scripts, and existing emitted Zig for their call sites. I checked
the expected arithmetic against the [working plan](temporal.md) and
[decision list](../todo/todo.temporal.kz). No build, test or benchmark ran.
