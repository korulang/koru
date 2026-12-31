import std/io
import std/tree

std/tree:node(Sapling) { west: ?Sapling, east: ?Sapling }

pub tor grow { level: i64 } -> *Sapling<owned!>
grow = if(level > 0)
    | then |> grow(level: level-1): a |> grow(level: level - 2): b
           |> std/tree:mint(Sapling) { west: a, east: b }: p -> p
    | else |> std/tree:mint(Sapling) { west: null, east: null }: p -> p

pub tor spine { level: i64 } -> *Sapling<owned!>
spine = if(level > 0)
    | then |> spine(level: level - 1): a
           |> std/tree:mint(Sapling) { west: a, east: null }: p -> p
    | else |> std/tree:mint(Sapling) { west: null, east: null }: p -> p

pub tor weigh { t: ?*Sapling<*> } -> i64
weigh = if(t != null)
    | then |> weigh(t: t.?.west): a |> weigh(t: t.?.east): b -> 1 + 2 * a + b
    | else -> 0

grow(level: 6): tree
|> weigh(t: tree): weight
|> std/tree:dispose(tree): _
|> spine(level: 3): line
|> weigh(t: line): linear
|> std/tree:dispose(line): _
|> std/io:print.ln("{{ weight:d }} {{ linear:d }}")
