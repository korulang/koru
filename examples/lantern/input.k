// THE LANTERN — a text adventure in pure Koru.
import std/io
import app/lantern

tor describe { room: i64 } -> string

describe = switch()
| [room == 0] -> "  Mouth of the cave. Cold air breathes out of the dark."
| [room == 1] -> "  The Dripping Hall. Water counts seconds on the stone."
| [room == 2] -> "  The Bone Ladder. Something climbed out of here once."
| [room == 3] -> "  A door of iron, with a keyhole shaped like a leaf."
| default -> "  The Vault. Gold, and the smell of very old air."

tor delve { room: i64 }

delve = if(room > 4)
| then |> std/io:print.ln("You climb back into daylight.")
| else |> describe(room): d |> std/io:print.ln(d) |> delve(room: room + 1)

std/io:print.ln("THE LANTERN")
app/lantern:light(): lamp |> delve(room: 0) |> app/lantern:douse(lamp)
