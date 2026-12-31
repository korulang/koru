import std/io
import std/field

// Include empty ranges, word boundaries and partial words at both ends.
std/field:new(bits: 192)
| field f |> for(0..64)
    ! each i |> std/field:set(f, i: i * 3)
    | done |> for(0..193)
        ! each start |> for(start..193)
            ! each stop |> std/field:count-zeros(f, lo: start, hi: stop): n |> std/io:print.ln("{{ n:d }}")
        | done |> std/field:free(f)
| err e |> std/io:print.ln("ERR {{ e:s }}")
