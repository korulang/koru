// PINS: a grid read in a tor's `-> expr` arrow body lowers like every
// other expression position. 697_017 pinned the produce arm
// (`| then -> g[i].v`); this is the same whole-program read-lowering
// question one syntactic position over — the arrow body is an
// `.expression` node too.
//
// RED TODAY (aspirational, found 2026-11-24 writing
// tests/benchmarks/020_levenshtein): `peek -> g[i].v + 1` reaches
// emitted Zig with `g` still a bare identifier —
// `use of undeclared identifier 'g'` at output_emitted.zig — because
// the read lowering does not visit the arrow-body position. The fix is
// lowering, not refusal: produce arms and `stored` values already
// lower grid reads; the arrow body is the same expression shape.
import std/io
import std/grid

std/grid:new(g, size: 8) { v: 0[i64] }
std/grid:stored { g[3].v: 42 }

pub tor peek { i: i64 } -> i64
peek -> g[i].v + 1

peek(i: 3): r
|> std/io:print.ln("{{ r:d }}")
