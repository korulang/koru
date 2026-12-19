// Ordinary print stays immediate. A flush makes prior writes visible,
// then the same writer accepts more data, including reused fmt scratch.
import std/io
import std/fmt

std/io:buffered()
| opened w |> std/io:write(w, text: "prefix")
    |> std/io:print("immediate-")
    |> std/io:flush(w)
    | done |> std/io:print.ln("-flushed") |> for(0..20000)
        ! each i |> std/fmt:ln("row {{ i:d }}"): line |> std/io:write.ln(w, line.text)
        | done |> std/io:write(w, text: "tail") |> std/io:finish(w)
            | done |> std/io:print.ln("-finished")
            | failed e |> std/io:eprint.ln(e)
    | failed e |> std/io:eprint.ln(e) |> std/io:finish(w)
        | done |> std/io:eprint.ln("lost write failure")
        | failed _ |> std/io:eprint.ln("finish failed")
| failed e |> std/io:eprint.ln(e)
