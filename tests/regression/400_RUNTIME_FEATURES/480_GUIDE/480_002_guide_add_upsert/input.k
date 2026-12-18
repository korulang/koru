// PIN (table identity): a guide key names one row. Attaching the same key
// twice upserts rather than appending, so the lookup reads the latest row.

import std/guides
import std/io

std/guides:add(book-flight -> error) { First lesson — stale after the second attach. }
std/guides:add(book-flight -> error) { Second lesson — the live row for this key. }

std/guides(book-flight -> error)
| guide t |> std/io:print.ln("{{ t:s }}")
| not-found |> std/io:print.ln("MISS")
