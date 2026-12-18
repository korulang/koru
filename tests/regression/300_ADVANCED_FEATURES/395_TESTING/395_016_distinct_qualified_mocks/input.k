import std/testing
import std/weights
import std/silence

test(Separate keys) {
    std/weights:key -> "A"
    std/silence:key -> "BBB"
    std/weights:key(tor: "x", branch: "y"): a |> assert(a.len == 1)
    std/silence:key(tor: "x", branch: "y"): b |> assert(b.len == 3)
}
