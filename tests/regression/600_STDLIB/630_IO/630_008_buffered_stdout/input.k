// Ordinary print stays immediate. A flush makes prior writes visible,
// then the same writer accepts more data, including reused fmt scratch.
import std/io
import std/fmt

// Nine bytes force a drain at this eight-byte site. A recursive open
// must leave the pending "x" alone. The next call can reuse the site.
tor small { depth: i64 }
small = if(depth > 0)
| then |> [size(8)]std/io:buffered()
    | opened w |> std/io:write(w, text: "123456789")
        |> std/io:print("-") |> std/io:write(w, text: "x")
        |> small(depth: depth - 1) |> std/io:finish(w)
        | done |> std/io:print.ln("!")
        | failed e |> std/io:eprint.ln(e)
    | failed e |> std/io:print(e)

std/io:buffered()
| opened w |> std/io:write(w, text: "prefix")
    |> std/io:print("immediate-")
    |> std/io:flush(w)
    | done |> std/io:print.ln("-flushed") |> small(depth: 2) |> small(depth: 2)
        |> for(0..20000)
            ! each i |> std/fmt:ln("row {{ i:d }}"): line |> std/io:write.ln(w, line.text)
            | done |> std/io:write(w, text: "tail") |> std/io:finish(w)
                | done |> std/io:print.ln("-finished")
                | failed e |> std/io:eprint.ln(e)
    | failed e |> std/io:eprint.ln(e) |> std/io:finish(w)
        | done |> std/io:eprint.ln("lost write failure")
        | failed _ |> std/io:eprint.ln("finish failed")
| failed e |> std/io:eprint.ln(e)

// A leading annotation belongs to the flow. Check its size in post.sh.
[size(1k)]std/io:buffered()
| opened w |> std/io:finish(w)
    | done |> _
    | failed e |> std/io:eprint.ln(e)
| failed e |> std/io:eprint.ln(e)
