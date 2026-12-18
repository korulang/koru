// PIN: an owned store column of a kebab-module type — `*std/string-map:...`
// — lowers its host path with the segment escaped (`@"koru_string-map"`),
// matching the module's own emitted namespace. Before the fix the store
// transform spliced the segment raw (`koru_string-map`, not a Zig
// identifier) and the backend never built.
import std/string-map
import std/store
import std/io

std/store:new(seen, capacity: 2) { *std/string-map:Map_string_i64<map!> }

std/string-map:new()
| map gm |> std/store:insert(seen) { gm }
    | row _ |> std/io:print.ln("stored")
    | full f |> std/string-map:free(m: f)
| err e |> std/io:print.ln("err")
