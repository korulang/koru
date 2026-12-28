// Binary fields, a runtime slice and an embedded NUL, exactly filling
// the scratch on the first call. The second call has an empty tail.
import std/fmt
import std/io

tor emit { tag: u8, word: u32, tail: string }
emit = std/fmt:ln("{{ @as([4]u8, @bitCast(word)):s }}"): raw
    |> [size(10)]std/fmt:ln("B\x00{{ tag:c }}{{ @as([4]u8, @bitCast(word)):s }}{{ tail:s }}!"): row
    |> std/io:print.ln("{{ row.text:s }}{{ raw.text:s }}")
    |> std/fmt:ln("len={{ row.text.len:d }} {{ tail:s }}"): summary
    |> std/io:print.ln(summary.text)

emit(tag: 255, word: 16909060, tail: "xy")
emit(tag: 0, word: 0, tail: "")
