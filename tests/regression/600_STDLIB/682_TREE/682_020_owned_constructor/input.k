import std/io
import std/tree

std/tree:node(Sapling) { west: ?Sapling, east: ?Sapling }

pub tor grow { level: i64 } -> *Sapling<owned!>
grow = if(level > 0)
    | then |> grow(level: level-1): a |> grow(level: level - 2): b
           |> std/tree:mint(Sapling) { west: a, east: b }: p -> p
    | else |> std/tree:mint(Sapling) { west: null, east: null }: p -> p

pub tor paired { level: i64 } -> *Sapling<owned!>
paired = if(level > 0)
    | then |> paired(level: level-1): a |> paired(level: level - 1): b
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
|> paired(level: 6): tree6
|> weigh(t: tree6): weight6
|> std/tree:dispose(tree6): _
|> paired(level: 4): tree4
|> weigh(t: tree4): weight4
|> std/tree:dispose(tree4): _
|> paired(level: 5): tree5
|> weigh(t: tree5): weight5
|> std/tree:dispose(tree5): _
|> std/io:print.ln("{{ weight:d }} {{ linear:d }} {{ weight6:d }} {{ weight4:d }} {{ weight5:d }}")
