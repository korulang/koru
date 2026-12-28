import std/io

pub tor measure { line: string } -> { total: i64, run: i64 }

measure = capture { total: -5[i64], run: 7[i64] }
! as a |> for(line)
    ! each ch |> if(ch == ',')
        | then |> captured { total: a.total + a.run, run: 0 }
        | else |> captured { run: a.run + 1 }
| captured r -> { r.total, r.run }

std/io:read-lines()
! line l |> measure(line: l): stats |> std/io:print.ln("{{ stats.total:d }} {{ stats.run:d }}")
| done _ |> _
| failed _ |> _
