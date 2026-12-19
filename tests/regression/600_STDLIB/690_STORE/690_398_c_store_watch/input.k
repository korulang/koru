// Singleton watches observe the settled value. Lifecycle interceptors
// on a plural store are a separate refusal in 690_399.

import std/io
import std/store

std/store:new(game) { hp: 0[i64] }

std/store:watch(game)
! hp v |> std/io:print.ln("hp {{ v:d }}")

std/store:stored { game.hp: 4 }
