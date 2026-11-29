// PIN (red): bare `{{ var }}` in std/fmt:ln defaults the spec to "any"
// (fmt.kz:206) which emits Zig `{any}` — on a string that prints the
// element list (`{ 104, 101, ... }`), not the text. std/io:print.ln
// refuses bare interpolation outright (KORU168); fmt:ln accepts it and
// silently produces wrong bytes at runtime. Surfaced by
// beji-dispatcher: "{{ base }}/beji/events/drain" yielded a byte list
// curl rejected as a malformed URL. Ruling owed: refuse bare like
// print.ln, or make string-typed vars format as text under :any/{}.

import std/io
import std/fmt

pub tor show { s: string }

show = std/fmt:ln("val={{ s }}"): u
    |> std/io:print.ln("{{ u.text:s }}")

show(s: "hello")
