// Copied control shape from green 640_018_replace_literal; only the surrounding
// tor makes the module-resident invocation executable from the mirror entry.
import std/io
import std/regex

pub tor run {}
run = std/regex:replace(input: "a12b345c", with: "X")
| `[0-9]+` r |> std/io:print.ln("{{ r:s }}")
