import std/io
import std/grid
import std/control

// dartc bench sieve.dart, ported naively:
//   listSieve  -- List.filled(limit+1, false): word-per-cell pool grid
//   byteSieve  -- Uint8List(limit+1):        byte-per-cell pool grid
// Both mark every multiple j = i+i, i+2i, ... <= limit for each unmarked i,
// fresh allocation per call, 4 iterations each, printing the prime count.

std/grid:pool(bools) { v: 0[i64] }
std/grid:pool(bytes) { v: 0[u8] }

// Inner mark loop. dartc runs `for j=i+i; j<=limit; j+=i` unconditionally;
// for i > limit/2 the range is empty, so the guard is semantics-preserving.
pub tor mark-b { i: usize }
mark-b = if(i <= 2000000)
    | then |> for(0..4000000 / i - 1)
        ! each k |> std/grid:stored { bools[i + i + k * i].v: 1 }

pub tor mark-y { i: usize }
mark-y = if(i <= 2000000)
    | then |> for(0..4000000 / i - 1)
        ! each k |> std/grid:stored { bytes[i + i + k * i].v: 1 }

pub tor count-b {} -> i64
count-b = capture { n: 0[i64] }
! as acc |> for(2..4000001)
    ! each i |> if(bools[i].v == 0)
        | then |> captured { n: acc.n + 1 } |> mark-b(i)
| captured r -> r.n

pub tor count-y {} -> i64
count-y = capture { n: 0[i64] }
! as acc |> for(2..4000001)
    ! each i |> if(bytes[i].v == 0)
        | then |> captured { n: acc.n + 1 } |> mark-y(i)
| captured r -> r.n

pub tor sieve-b {} -> i64
sieve-b = std/grid:pool-alloc(bools, size: 4000001)
|> count-b(): c
|> std/grid:pool-free(bools) -> c

pub tor sieve-y {} -> i64
sieve-y = std/grid:pool-alloc(bytes, size: 4000001)
|> count-y(): c
|> std/grid:pool-free(bytes) -> c

for(0..4)
! each _ |> sieve-b(): c1 |> std/io:print.ln("{{ c1:d }}")
    |> sieve-y(): c2 |> std/io:print.ln("{{ c2:d }}")
