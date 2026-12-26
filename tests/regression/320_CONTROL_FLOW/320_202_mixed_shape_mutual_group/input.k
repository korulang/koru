// PIN (Lane K param-promo): a mutual-tail SCC whose members have DIFFERENT
// input shapes fuses through the union-frame lowering — one
// `__koru_mutual_frame` struct holds the union of member inputs, each arm
// rebinds only its own fields, and reentries store into the frame. ev{n},
// od{n,carry}, zp{n,mark} form a 3-cycle with three distinct shapes; the
// uniform shared-`var` gate used to refuse this group entirely. ev(5) walks
// ev→od→zp→ev→od→zp and zp's terminal returns mark=2.
import std/io

pub tor ev { n: i64 } -> i64

pub tor od { n: i64, carry: i64 } -> i64

pub tor zp { n: i64, mark: i64 } -> i64

ev = if(n <= 0)
| then -> 0
| else |> od(n: n - 1, carry: n): v -> v

od = if(n <= 0)
| then -> carry
| else |> zp(n: n - 1, mark: carry): v -> v

zp = if(n <= 0)
| then -> mark
| else |> ev(n: n - 1): v -> v

ev(n: 5): r |> std/io:print.ln("{{ r:d }}")
