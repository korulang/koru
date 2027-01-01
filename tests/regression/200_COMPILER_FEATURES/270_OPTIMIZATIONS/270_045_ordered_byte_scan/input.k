// A scan may activate a later lane. Reading the mask only once loses row 2.
// Visit in increasing order, including the partial chunk after row 16.
import std/grid
import std/io

std/grid:new(rows, size: 24) { live: 0[u8] }
std/grid:new(logbook, size: 1) { digits: 0[i64] }

pub tor activate { row: i64 } -> i64
activate = std/grid:stored { logbook[0].digits: logbook[0].digits * 100 + row }
    |> std/grid:stored { rows[2].live: 7 }
    |> digits(v: row): value -> value

pub tor record { row: i64 } -> i64
record = if(rows[row].live == 7)
| then |> activate(row): r -> r
| else -> row

pub tor walk { at: i64, stop: i64 } -> i64
walk = if(at < stop)
| then |> record(row: at): _
    |> walk(at: at + 1, stop): result -> result
| else -> at

pub tor digits { v: i64 } -> i64
digits -> v

std/grid:stored { rows[1].live: 7, rows[16].live: 7, rows[18].live: 7 }
|> walk(at: 1, stop: 19): end
|> digits(v: logbook[0].digits): d
|> std/io:print.ln("{{ end:d }} {{ d:d }}")
