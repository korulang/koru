// PIN: std/bridge:transitions drains the keys a run's dispatches resolved to —
// one string per step, edge form `<tor>-><branch>` first, then the bare
// tor-level key — and a second drain is empty (never replayed). The runtime
// reports; injecting teaching from them is the loop's decision, not the
// bridge's.

import std/bridge
import std/io
import app/session

[with]std/bridge:create(id: "session-1", scope: "files"): br |> run(br, source: "open(path: \"a.txt\")")
| result _ |> std/bridge:transitions(br): keys |> for(0..keys.len)
    ! each i |> std/io:print.ln("key {{ keys[i]:s }}")
    | done |> std/bridge:transitions(br): keys2 |> std/io:print.ln("-- first drain {{ keys.len:d }}, second {{ keys2.len:d }}")
| partial _ |> std/io:print.ln("FAIL: partial")
| unhandled-branch _ |> std/io:print.ln("FAIL: unhandled-branch")
| defined d1 |> std/io:print.ln("FAIL: defined {{ d1:s }}")
| error runerr |> std/bridge:error-decode(e: runerr)
    | exhausted _ |> std/io:print.ln("FAIL: exhausted")
    | parse-error _ |> std/io:print.ln("FAIL: parse error")
    | validation-error _ |> std/io:print.ln("FAIL: validation error")
    | shape-error _ |> std/io:print.ln("FAIL: shape error")
    | event-denied _ |> std/io:print.ln("FAIL: event denied")
    | dispatch-error e1 |> std/io:print.ln("FAIL: {{ e1.message:s }}")
    | scope-not-found _ |> std/io:print.ln("FAIL: scope not found")
| residue _ |> std/io:print.ln("FAIL: residue outcome")
