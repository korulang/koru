// COMPILE_ONLY coverage witness: `std/pump:spawn` is registration-only —
// the honest observable surface is the emitted thread-spawn driver.
import std/io
import std/pump
import app/lib

std/pump:create(main)
| drained |> std/io:print.ln("drained")

std/pump(main)
! step |> app/lib:step()
! live |> app/lib:live()

std/pump:spawn(main)
