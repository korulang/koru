import std/io
import std/field

// Test empty ranges and partial words with zero, one or two 2048-bit offsets.
std/field:new(bits: 4288)
| field f |> for(0..1430)
    ! each i |> std/field:set(f, i: i * 3)
    | done |> for(0..3)
        ! each batch |> for(0..193)
            ! each start |> for(start..193)
                ! each stop |> std/field:count-zeros(f, lo: start, hi: stop + batch * 2048): n |> std/io:print.ln("{{ n:d }}")
        | done |> std/field:free(f)
| err e |> std/io:print.ln("ERR {{ e:s }}")
