// A Proto-backed track lowers its aligned table into one sample flow per
// value column: `entrance-pos-x(ms)`, `entrance-opacity(ms, peak)` and
// `entrance-visible(ms)`. pos.x and opacity interpolate linearly between
// keyed instants, visible steps, and the last keyed value holds past its
// endpoint. Every flow is a pure function of its arguments — no clock, no
// history — so a repeated ms with a different peak re-reads the peak and a
// backward seek answers from the keys alone. pos.y is deliberately
// untracked: no column names it, so the track leaves it untouched.
import std/io
import std/proto
import std/tracker

std/proto:f64(Opacity)

std/proto(Position) {
    x: f64
    y: f64
}

std/proto(Character) {
    pos: Position
    opacity: Opacity
    visible: bool
}

// The actions column resolves to declared `tor`s; this test samples only,
// so the calls are never delivered — the bodies just need to exist.
tor begin {}
begin = std/io:print.ln("begin")

tor settled { at: u64 }
settled = std/io:print.ln("settled at={{ at:d }}")

tor announce { at: u64 }
announce = std/io:print.ln("announce at={{ at:d }}")

tor hide { at: u64 }
hide = std/io:print.ln("hide at={{ at:d }}")

std/tracker(entrance, on: Character, peak: Opacity) {
    ms    pos.x linear    opacity linear    visible step    actions
      0           -100                 0    true            begin
    200             10                 .    .               .
    350              0              peak    .               settled, announce
    800              .                 .    false           hide
}

// One pose through all three tracked columns against the live peak.
tor pose { ms: u64, peak: f64 } -> { x: f64, o: f64, v: bool }
pose = entrance-pos-x(ms): x
    |> entrance-opacity(ms, peak): o
    |> entrance-visible(ms): v -> { x, o, v }

pose(ms: 0, peak: 1.0): p0
    |> std/io:print.ln("t=0 peak=1 x={{ p0.x:f }} opacity={{ p0.o:f }} visible={{ p0.v:any }}")
pose(ms: 200, peak: 1.0): p1
    |> std/io:print.ln("t=200 peak=1 x={{ p1.x:f }} opacity={{ p1.o:f }} visible={{ p1.v:any }}")
// The same ms with a halved peak must halve the opacity answer — a cache
// keyed on time alone would replay 4/7.
pose(ms: 200, peak: 0.5): p2
    |> std/io:print.ln("t=200 peak=0.5 x={{ p2.x:f }} opacity={{ p2.o:f }} visible={{ p2.v:any }}")
pose(ms: 800, peak: 1.0): p3
    |> std/io:print.ln("t=800 peak=1 x={{ p3.x:f }} opacity={{ p3.o:f }} visible={{ p3.v:any }}")
// A backward seek re-derives every column from the keys.
pose(ms: 175, peak: 1.0): p4
    |> std/io:print.ln("t=175 peak=1 x={{ p4.x:f }} opacity={{ p4.o:f }} visible={{ p4.v:any }}")
pose(ms: 275, peak: 1.0): p5
    |> std/io:print.ln("t=275 peak=1 x={{ p5.x:f }} opacity={{ p5.o:f }} visible={{ p5.v:any }}")
