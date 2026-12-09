// Pins the custody-aware ordinal bridge seam: evaluator-style fixed i64 rows
// invoke registered capabilities over a live bridge. Kind 1 carries an inline
// integer; kind 2 carries the pool's opaque numeric activation identity. Token
// strings remain substrate-internal. Mint/use/seal/close transitions are
// enforced, and fabricated, dead, and wrong-state refs are machine refusal
// classes rather than panics.
import std/io
import std/bridge
import std/runtime
import ordlib/res

std/runtime:register(scope: "ordres") {
    ordlib.res:mint -> mint(1)
    ordlib.res:grab -> grab(1)
    ordlib.res:seal -> seal(1)
    ordlib.res:close -> close(1)
    ordlib.res:close-sealed -> closesealed(1)
    ordlib.res:echo -> echo(1)
}

tor zeros8 { } -> [8]i64
zeros8 -> [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }
tor k2row { } -> [8]i64
k2row -> [8]i64{ 2, 0, 0, 0, 0, 0, 0, 0 }
tor k1row { } -> [8]i64
k1row -> [8]i64{ 1, 0, 0, 0, 0, 0, 0, 0 }
tor set0 { xs: [8]i64, x: i64 } -> [8]i64
set0 = capture { xs, x }
    ! as a |> captured { xs[0]: a.x }
    | captured r -> r.xs

tor check { ok: bool, tag: string }
check = if(ok)
    | then |> std/io:print.ln("PASS {{ tag:s }}")
    | else |> std/io:print.ln("RED {{ tag:s }}")

[with]std/bridge:create(id: "ord", scope: "ordres"): br
|> zeros8(): z
|> k2row(): k2
|> k1row(): k1
|> std/bridge:invoke-ordinal(br, capability: 0, argcount: 0, fieldrows: z, kinds: z, plainints: z, bridgerefs: z): rm
|> check(ok: rm.failure == 0 and rm.kind == 2 and rm.bridgeref > 0, tag: "ORD-001 mint machine-success opaque-ref")
|> set0(xs: z, x: rm.bridgeref): ref1
|> std/bridge:invoke-ordinal(br, capability: 1, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: ref1): ru
|> check(ok: ru.failure == 0 and ru.kind == 1 and ru.plainint == 42, tag: "ORD-002 use correct-state inline42")
|> std/bridge:invoke-ordinal(br, capability: 2, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: ref1): rs
|> check(ok: rs.failure == 0 and rs.kind == 2 and rs.bridgeref > 0, tag: "ORD-003 seal discharge-opened mint-sealed")
|> set0(xs: z, x: rs.bridgeref): refsealed
|> std/bridge:invoke-ordinal(br, capability: 1, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: refsealed): rw
|> check(ok: rw.failure == 8, tag: "ORD-004 wrong-state machine-refusal")
|> std/bridge:invoke-ordinal(br, capability: 4, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: refsealed): rcs
|> check(ok: rcs.failure == 0 and rcs.kind == 0, tag: "ORD-005 close-sealed machine-success")
|> std/bridge:invoke-ordinal(br, capability: 1, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: refsealed): rd
|> check(ok: rd.failure == 6, tag: "ORD-006 dead-token machine-refusal")
|> set0(xs: z, x: 999999): forgedref
|> std/bridge:invoke-ordinal(br, capability: 1, argcount: 1, fieldrows: z, kinds: k2, plainints: z, bridgerefs: forgedref): rf
|> check(ok: rf.failure == 5, tag: "ORD-007 fabricated-token machine-refusal")
|> set0(xs: z, x: 777): introw
|> std/bridge:invoke-ordinal(br, capability: 5, argcount: 1, fieldrows: z, kinds: k1, plainints: introw, bridgerefs: z): rp
|> check(ok: rp.failure == 0 and rp.kind == 1 and rp.plainint == 778, tag: "ORD-008 plain-int-control inline778")
|> std/bridge:close(br)
