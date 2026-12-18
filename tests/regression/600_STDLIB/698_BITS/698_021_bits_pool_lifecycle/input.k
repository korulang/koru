// PINS the pool lifecycle: `pool` declares the shape with no extent,
// `alloc` decides it in BITS once the program knows it, verbs work
// unchanged, `free` hands the lanes back and zeroes the extent — the
// `__koru_bits` floor then makes every later access the same loud
// trap as touching a pool before alloc.
import std/io
import std/bits

std/bits:pool(wheel)

std/bits:alloc(wheel, bits: 200)
|> std/bits:set(wheel, i: 199)
|> std/bits:flip(wheel, i: 7)
|> std/bits:test(wheel, i: 199): w199
|> std/bits:test(wheel, i: 7): w7
|> std/bits:test(wheel, i: 0): w0
|> std/io:print.ln("w199={{ w199:any }} w7={{ w7:any }} w0={{ w0:any }}")
|> std/bits:free(wheel)
