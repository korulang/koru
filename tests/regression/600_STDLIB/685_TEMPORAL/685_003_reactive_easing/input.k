// A live peak over one fixed 50 ms segment. Positions arrive in
// nanoseconds; the labels show milliseconds. The repeated 25 ms row
// changes only the peak — a cache keyed on time alone would replay the
// first answer — and the last row seeks backward to 12.5 ms, which a
// forward-only cursor cannot produce. No clock is read and no history
// is kept: every row is a pure function of its arguments.
import std/signal
import std/io

// One position through both curves against one live peak.
tor ramp { elapsed: u64, duration: u64, peak: f64 } -> { lin: f64, quad: f64 }
ramp = std/signal:progress(elapsed, duration): p
    |> std/signal:ease-linear(p): lw
    |> std/signal:sample(start: 0.0, target: peak, weight: lw): lin
    |> std/signal:ease-in-quad(p): qw
    |> std/signal:sample(start: 0.0, target: peak, weight: qw): quad -> { lin, quad }

ramp(elapsed: 0, duration: 50000000, peak: 8.0): r0
    |> std/io:print.ln("pos=0 peak=8 lin={{ r0.lin:f }} quad={{ r0.quad:f }}")
ramp(elapsed: 25000000, duration: 50000000, peak: 8.0): r1
    |> std/io:print.ln("pos=25 peak=8 lin={{ r1.lin:f }} quad={{ r1.quad:f }}")
ramp(elapsed: 25000000, duration: 50000000, peak: 4.0): r2
    |> std/io:print.ln("pos=25 peak=4 lin={{ r2.lin:f }} quad={{ r2.quad:f }}")
ramp(elapsed: 50000000, duration: 50000000, peak: 8.0): r3
    |> std/io:print.ln("pos=50 peak=8 lin={{ r3.lin:f }} quad={{ r3.quad:f }}")
ramp(elapsed: 75000000, duration: 50000000, peak: 8.0): r4
    |> std/io:print.ln("pos=75 peak=8 lin={{ r4.lin:f }} quad={{ r4.quad:f }}")
ramp(elapsed: 12500000, duration: 50000000, peak: 8.0): r5
    |> std/io:print.ln("pos=12.5 peak=8 lin={{ r5.lin:f }} quad={{ r5.quad:f }}")

// Interrupt the linear ramp at 25 ms — the sampled value is 4 — and
// return to zero over the same 50 ms segment. Halfway back reads 2,
// the end reads 0.
std/signal:progress(elapsed: 25000000, duration: 50000000): hit-p
    |> std/signal:ease-linear(p: hit-p): hit-w
    |> std/signal:sample(start: 0.0, target: 8.0, weight: hit-w): taken
    |> std/signal:progress(elapsed: 25000000, duration: 50000000): mid-p
    |> std/signal:ease-linear(p: mid-p): mid-w
    |> std/signal:sample(start: taken, target: 0.0, weight: mid-w): halfway
    |> std/signal:progress(elapsed: 50000000, duration: 50000000): tail-p
    |> std/signal:ease-linear(p: tail-p): tail-w
    |> std/signal:sample(start: taken, target: 0.0, weight: tail-w): tail
    |> std/io:print.ln("return start={{ taken:f }} halfway={{ halfway:f }} end={{ tail:f }}")

// The weight is not clamped: an overshooting curve output above 1 and
// an elastic output below 0 both reach the sample unchanged.
std/signal:sample(start: 0.0, target: 8.0, weight: 1.25): over
    |> std/signal:sample(start: 0.0, target: 8.0, weight: -0.25): ela
    |> std/io:print.ln("overshoot={{ over:f }} elastic={{ ela:f }}")
