import std/testing
import std/io

// Only the inferred release prints the golden line.
pub tor acquire { name: string } -> string<held!>
acquire -> name

pub tor release { name: string<!held> }
release = std/io:print.ln("{{ name:s }}")

pub tor checks {}
checks = acquire(name: "mod asserts passed"): token
|> assert.eq(expected: 3, actual: 3)
|> assert.contains(haystack: "hello world", needle: "wor")
