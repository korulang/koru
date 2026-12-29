// Discarding the value still runs the watch body once per write.
import std/io
import std/store

std/store:new(game) { entities: 0[i64] }

std/store:watch(game)
! entities _ |> std/io:print.ln("changed")

std/store:stored { game.entities: 1 }
std/store:stored { game.entities: 2 }
