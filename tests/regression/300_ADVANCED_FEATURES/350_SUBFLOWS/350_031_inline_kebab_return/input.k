// The then arm inlines an immediate call as a typed block. Its declaration
// must use the same Zig spelling as the later store write.
import std/io
import std/store
std/store:new(samples, capacity: 4) { level: i32 }

tor gain { v: i32 } -> i32
gain -> if (v == 0) 1 else 7

tor adjust { amount: i32 }
adjust = std/store:query(samples)
    ! first row |> std/store:query(samples)
        ! first other |> if (other.level == amount)
            | then |> gain(v: amount): extra-gain
                |> gain(v: extra-gain): final-gain
                |> std/store:stored { row.level: extra-gain + final-gain }

std/store:insert(samples) { level: 5 }
adjust(amount: 5)
std/store:query(samples)
    ! first row |> std/io:print.ln("gain {{ row.level:d }}")
