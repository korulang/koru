// PIN: std/guides:keyword — the open-channel tier. A `keyword(Name)` block
// harvests "matches"/"prose" at compile time into guide_table.txt; the
// keyword-scan tor fires `fire` once per matching row and always ends `done`.
// This pins the transform harvest (row lands in the table) and the runtime
// scan (regex fires on conversation text, misses cleanly).

import std/guides
import std/io

std/guides:keyword(Upgrade) {
   "matches": "upgrad|first.*class",
   "prose": "cabin upgrade is not modification"
}

tor scan { src: string }
scan = std/guides:keyword-scan(text: src)
! fire h |> std/io:print.ln("HIT {{ h.key:s }} :: {{ h.prose:s }}")
| done |> std/io:print.ln("done-no-hit")

[with]scan(src: "I'd like a cabin upgrade please")
|> scan(src: "hello there")
