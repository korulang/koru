// PINS: the effectful-proc inline splice's param-discard strip is
// text-aware — discard-shaped lines inside a `\\` multiline string are
// string data and reach the output verbatim, while a real standalone
// `_ = <param>;` on its own line still strips. The splice prologue already
// emits `_ = &param;` per bound arg, so a kept `_ = param;` is the
// double-discard Zig rejects (the 400_142 shape, multi-line variant).
// (`/* */` block comments cannot appear here at all — they are not Zig;
// the mask's block-comment arm is pinned by the codegen_utils unit tests.)

import std/io
import app/lib/streamer

app/lib/streamer:drip(n: 3, label: "x")
! note i |> std/io:print.ln("note {{ i:d }}")
| done t |> std/io:print.ln("done {{ t:d }}")
