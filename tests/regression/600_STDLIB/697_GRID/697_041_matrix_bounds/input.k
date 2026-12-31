import std/io
import std/grid

const { n: 17 }
std/grid:new(a, size: 289) { v: 0.0[f32] }
std/grid:new(b, size: 289) { v: 0.0[f32] }
std/grid:new(c, size: 289) { v: 17.0[f32] }
std/grid:new(d, size: 289) { v: 17.0[f32] }
std/grid:new(e, size: 289) { v: 17.0[f32] }

for(0..n)
! each i |> for(0..n)
    ! each j |> std/grid:stored {
        a[i * n + j].v: @as(f32, @floatFromInt(i + j + 1)) / 13.0
    } |> std/grid:stored {
        b[i * n + j].v: @as(f32, @floatFromInt(i * 2 + j + 1)) / 17.0
    }

pub tor prefix { hi: usize }
prefix = for(0..hi)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { c[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> for(0..n)
                ! each j |> std/grid:stored { c[i * n + j].v: c[i * n + j].v + a[i * n + k].v * b[k * n + j].v }

prefix(hi: 10)

pub tor suffix { lo: usize }
suffix = for(lo..n)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { d[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> for(0..n)
                ! each j |> std/grid:stored { d[i * n + j].v: d[i * n + j].v + a[i * n + k].v * b[k * n + j].v }

suffix(lo: 6)

pub tor literal { lo: usize, hi: usize }
literal = for(lo..hi)
    ! each i |> for(0..17)
        ! each col |> std/grid:stored { e[i * 17 + col].v: 0.0 }
        | done |> for(0..17)
            ! each k |> for(0..17)
                ! each j |> std/grid:stored { e[i * 17 + j].v: e[i * 17 + j].v + a[i * 17 + k].v * b[k * 17 + j].v }

literal(lo: 0, hi: 17)

pub tor bits { v: f32 } -> i32
bits -> @as(i32, @bitCast(v))

for(0..289)
! each cell |> bits(v: c[cell].v): first
    |> bits(v: d[cell].v): last
    |> bits(v: e[cell].v): allRows
    |> std/io:print.ln("{{ first:d }} {{ last:d }} {{ allRows:d }}")
