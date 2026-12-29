import std/io
import std/grid

std/grid:new(cells, size: 3) { v: 0[i64] }
std/grid:stored { cells[0].v: 1 }
std/grid:stored { cells[1].v: 2 }
std/grid:stored { cells[2].v: 3 }

std/grid:sweep(cells)
! sweep c |> std/io:print("{{ c.v:d }}")

[order(reverse)]std/grid:sweep(cells)
! sweep c when c.v != 2 |> std/io:print("{{ c.v:d }}")

for(0..3)
    ! each _ |> [order(alternating)]std/grid:sweep(cells)
        ! sweep c |> std/io:print("{{ c.v:d }}")

// A second site starts forward, independent of the first site's three calls.
[order(alternating)]std/grid:sweep(cells)
! sweep c |> std/io:print("{{ c.v:d }}")

[order(forward)]std/grid:sweep(cells)
! sweep c |> std/io:print("{{ c.v:d }}")
