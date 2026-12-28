import std/testing

tor match { path: string, pattern: string }
| ok { path: string, result: string }
| no-match

// Omit only result so the mock fails at the declared branch payload.
test(Missing result in match mock) {
    match => ok { path: "/" }
    match(path: "/", pattern: "/")
    | ok hit |> assert(hit.result.len == 1)
}
