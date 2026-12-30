// Sieve of Eratosthenes, odds-only + stepMask word-wise marking — the fast path.
// bit b is the odd number 2b+1, so prime p has a uniform bit-stride of p, which
// std/field:strike marks word-wise (one OR per 64-bit word, NEON-lowered, doubled
// cycle to drop the scalar tail) + an 8-way byte scatter for large strides, in pure
// Koru. Expected: 78,498 primes <= 1,000,000. (Contrast 2107: the elegant mod-30030 wheel,
// which does less work but scatters — a vectorization dead-end. See the blog.)
import std/io
import std/field

std/field:new(bits: 500000)
| field f |> for(1..500)
    ! each i |> std/field:test(f, i): pv |> if(pv == 0)
        | then |> std/field:strike(f, from: 2 * i * (i + 1), stride: 2 * i + 1, limit: 499999)
    | done |> std/field:count-zeros(f, lo: 1, hi: 500000): c |> std/io:print.ln("{{ c + 1:d }}") |> std/field:free(f)
| err e |> std/io:print.ln("ERR {{ e:s }}")

// Check the same field reduction on an unaligned interval with nonzero seeds.
// The second scan has a different predicate and a dependent update.
std/field:new(bits: 142)
| field bits |> std/field:set(f: bits, i: 63) |> std/field:set(f: bits, i: 128)
    |> capture { n: 7[i64], mask: 13[i64] }
    ! as totals |> for(5..139)
        ! each j |> std/field:test(f: bits, i: j): flag |> if(flag == 0)
            | then |> captured { n: totals.n + 1, mask: totals.mask ^ @as(i64, @intCast(2 * j + 1)) }
    | captured out |> std/io:print.ln("{{ out.n:d }} {{ out.mask:d }}")
        |> capture { n: 0[i64], mask: 0[i64] }
        ! as slow |> for(5..139)
            ! each j |> std/field:test(f: bits, i: j): flag |> if(flag == 1)
                | then |> captured { n: slow.n + 1, mask: slow.mask ^ slow.n }
        | captured result |> std/field:free(f: bits) |> std/io:print.ln("{{ result.n:d }} {{ result.mask:d }}")
| err e |> std/io:print.ln("ERR {{ e:s }}")
