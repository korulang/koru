// Mirror 630_008. Immediate output must precede the buffered prefix.
import std/io

pub tor run {}
run = std/io:buffered()
| opened w |> std/io:write(w, text: "prefix")
    |> std/io:print("immediate-") |> std/io:finish(w)
    | done |> std/io:print.ln("-finished")
    | failed e |> std/io:eprint.ln(e)
| failed e |> std/io:eprint.ln(e)
