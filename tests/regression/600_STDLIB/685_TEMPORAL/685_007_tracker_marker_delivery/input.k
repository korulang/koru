// The actions column delivers markers, not just shape: `entrance-enter`
// fires the zero-ms calls once, and `entrance-advance(prev, curr)` visits
// (prev, curr] in ms order with source order inside an instant. One
// 0→800 advance and the split 0→350, 350→350, 350→800 print the same
// ordered calls; a repeated or backward boundary delivers nothing; and
// sampling a column directly never fires a call. `settled`/`announce`/
// `hide` take the crossing ms as their one u64 param — announce re-reads
// `visible` at 350 (true) and hide at 800 (false), the sampled-at-the-
// instant behavior the spec asks of marker actions.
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

tor begin {}
begin = std/io:print.ln("begin")

tor settled { at: u64 }
settled = std/io:print.ln("settled at={{ at:d }}")

tor announce { at: u64 }
announce = entrance-visible(ms: at): v
    |> std/io:print.ln("announce at={{ at:d }} visible={{ v:any }}")

tor hide { at: u64 }
hide = entrance-visible(ms: at): v
    |> std/io:print.ln("hide at={{ at:d }} visible={{ v:any }}")

std/tracker(entrance, on: Character, peak: Opacity) {
    ms    pos.x linear    opacity linear    visible step    actions
      0           -100                 0    true            begin
    200             10                 .    .               .
    350              0              peak    .               settled, announce
    800              .                 .    false           hide
}

// One crossing: entry fires the zero marker, then a single advance
// delivers 350's pair in source order and 800's call.
entrance-enter()
    |> std/io:print.ln("-- enter done")
entrance-advance(prev: 0, curr: 800)
    |> std/io:print.ln("-- one-shot done")

// The same journey split at the marker: the repeated 350→350 boundary
// is empty, and the pieces deliver exactly the one-shot's calls.
entrance-enter()
    |> entrance-advance(prev: 0, curr: 350)
    |> entrance-advance(prev: 350, curr: 350)
    |> entrance-advance(prev: 350, curr: 800)
    |> std/io:print.ln("-- split done")

// A backward span and a repeated far boundary both deliver nothing.
entrance-advance(prev: 800, curr: 350)
    |> entrance-advance(prev: 800, curr: 800)
    |> std/io:print.ln("-- empty spans done")

// Sampling is effect-free: visible@275 answers from the keys and no
// marker fires.
entrance-visible(ms: 275): v
    |> std/io:print.ln("sample-only visible@275={{ v:any }}")
