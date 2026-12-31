// Width 129 leaves one column and one reduction term after full panels.
// Keep 17.0 in every row outside the requested ranges.
import std/io
import std/grid

const { n: 129 }
std/grid:new(a, size: 16641) { v: 0.0[f32] }
std/grid:new(b, size: 16641) { v: 0.0[f32] }
std/grid:new(c, size: 16641) { v: 17.0[f32] }
std/grid:new(d, size: 16641) { v: 17.0[f32] }
std/grid:new(e, size: 16641) { v: 17.0[f32] }
std/grid:new(f, size: 16641) { v: 17.0[f32] }

for(0..n)
! each i |> for(0..n)
    ! each j |> std/grid:stored {
        a[i * n + j].v: @as(f32, @floatFromInt(i + j + 1)) / 13.0
    } |> std/grid:stored {
        b[i * n + j].v: @as(f32, @floatFromInt(i * 2 + j + 1)) / 17.0
    }

pub tor multiply { lo: usize, hi: usize }
multiply = for(lo..hi)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { c[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> capture { aik: a[i * n + k].v }
                ! as row |> for(0..n)
                    ! each j |> std/grid:stored { c[i * n + j].v: c[i * n + j].v + row.aik * b[k * n + j].v }

multiply(lo: 1, hi: 7)
multiply(lo: 9, hi: 12)
multiply(lo: 13, hi: 13)
multiply(lo: 128, hi: n)

// Direct reads with the same row ranges.
pub tor direct { lo: usize, hi: usize }
direct = for(lo..hi)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { d[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> for(0..n)
                ! each j |> std/grid:stored { d[i * n + j].v: d[i * n + j].v + a[i * n + k].v * b[k * n + j].v }

direct(lo: 1, hi: 7)
direct(lo: 9, hi: 12)
direct(lo: 13, hi: 13)
direct(lo: 128, hi: n)

// Both spellings also work with the full row range.
for(0..n)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { e[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> capture { aik: a[i * n + k].v }
                ! as row |> for(0..n)
                    ! each j |> std/grid:stored { e[i * n + j].v: e[i * n + j].v + row.aik * b[k * n + j].v }

for(0..n)
    ! each i |> for(0..n)
        ! each col |> std/grid:stored { f[i * n + col].v: 0.0 }
        | done |> for(0..n)
            ! each k |> for(0..n)
                ! each j |> std/grid:stored { f[i * n + j].v: f[i * n + j].v + a[i * n + k].v * b[k * n + j].v }

pub tor bits { v: f32 } -> i32
bits -> @as(i32, @bitCast(v))

for(0..16641)
! each cell |> bits(v: c[cell].v): part
    |> bits(v: d[cell].v): partDirect
    |> bits(v: e[cell].v): whole
    |> bits(v: f[cell].v): wholeDirect
    |> std/io:print.ln("{{ part:d }} {{ partDirect:d }} {{ whole:d }} {{ wholeDirect:d }}")
