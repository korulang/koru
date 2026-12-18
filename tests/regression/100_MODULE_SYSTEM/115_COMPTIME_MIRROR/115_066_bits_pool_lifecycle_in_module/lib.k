import std/io
import std/bits

std/bits:pool(wheel)

pub tor run {}
run = std/bits:alloc(wheel, bits: 200)
|> std/bits:set(wheel, i: 199)
|> std/bits:flip(wheel, i: 7)
|> std/bits:test(wheel, i: 199): w199
|> std/bits:test(wheel, i: 7): w7
|> std/bits:test(wheel, i: 0): w0
|> std/io:print.ln("w199={{ w199:any }} w7={{ w7:any }} w0={{ w0:any }}")
|> std/bits:free(wheel)
