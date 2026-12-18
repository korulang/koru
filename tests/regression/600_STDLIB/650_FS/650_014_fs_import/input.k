// A consumer that discards the line stream has no direct dependency on std/io.
// The std/io:allocated! obligation belongs to std/fs:watch.
import std/fs

std/fs:read-lines(path: "input.k")
! line _ |> _
| done _ |> _
| failed _ |> _
