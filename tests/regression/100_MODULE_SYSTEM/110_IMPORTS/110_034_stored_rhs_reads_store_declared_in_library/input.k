// A `stored` block's RHS is lowered at the WRITE SITE, and a rule body is
// transplanted into the store's qbody — so the site can sit in a module that
// is not the READ store's declaring module. `clock` lives in lib/clocks;
// the rule's `stored { e.stamp: clock.now }` is emitted inside world's
// generated units under the ENTRY module. The cell read must carry the
// declaring module's namespace prefix (`koru_lib.koru_clocks.`), or the
// backend sees a bare `__koru_store_clock` — an undeclared identifier.
//
// This is the stored-RHS half of 110_022's boundary: that test pins a write
// SPelled in an imported module reaching an entry-declared store; this one
// pins a transplanted rule body's RHS reaching a LIBRARY-declared store.
import std/io
import std/store
import app/lib/clocks

std/store:new(world, capacity: 4) { id: i64, stamp: i64, entry: i64 }

std/store:insert(world) { id: 1, stamp: 0, entry: 0 }
|> std/io:print.ln("inserted")

std/store:stored { clock.now: 42 }
std/io:print.ln("top-level sees clock={{ clock.now:d }}")

[name(probe)]std/store:rule(world)
! row e when clock.now >= 10 and e.stamp == 0
    |> std/io:print.ln("cross-module body print: clock={{ clock.now:d }}")
    |> std/store:stored { e.stamp: clock.now, e.entry: clock.now }

std/store:stripe(world)

std/store:query(world)
! query e |> std/io:print.ln("final row id={{ e.id:d }} stamp={{ e.stamp:d }} entry={{ e.entry:d }}")
