// PIN: fs:watch on a path that does not exist refuses with `failed`
// carrying "watch path does not exist" — the watch cannot baseline a
// root that isn't there.
import std/io
import std/fs

std/fs:watch(path: "tests/regression/600_STDLIB/650_FS/650_012_watch_missing/no-such-path")
! changed e |> std/io:print.ln("{{ e.kind:t }} {{ e.entry:t }} {{ e.path:s }}")
| done |> std/io:print.ln("done")
| failed e |> std/io:print.ln("failed {{ e:s }}")
