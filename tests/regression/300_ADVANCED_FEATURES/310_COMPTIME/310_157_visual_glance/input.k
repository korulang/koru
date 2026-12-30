import std/io
import std/visual

std/visual:module { "glyph": "📡", "accent": "#35E29F", "image": "./radio.svg" }

std/visual(my-tor) {
    "glyph": "📨",
    "ask": "❓",
    "ask.timeout": "⏱",
    "done": "📬"
}
pub tor my-tor { payload: i64 }
! ask i64
    | halved i64
    | timeout
| done i64

my-tor = ask(payload)
| halved v => done v
| timeout => done 0

pub tor echo { n: i64 } -> i64
echo -> n

my-tor(payload: 20)
! ask n => halved n - 10
| done r |> std/io:print.ln("{{ r:d }}")
