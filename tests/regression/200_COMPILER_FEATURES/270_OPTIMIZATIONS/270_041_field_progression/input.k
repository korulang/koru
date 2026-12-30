import std/io
import std/field

const { sieve_bits: 131101 }
const { pass_count: 300 }

pub tor tick { limit: i64, passes: i64, acc: i64 }
| live { limit: i64, passes: i64, acc: i64 }
| expired i64

tick = if(passes < limit)
| then => live { limit, passes, acc }
| else => expired acc

pub tor run { limit: i64 } -> i64

run = #L tick(limit, passes: 0, acc: 0)
| live l |> std/field:new(bits: sieve_bits)
    | field f |> for(1..40)
        ! each i |> for(0..(sieve_bits - 1 - (7 * i + 3)) / (4 + i * 2) + 1)
            ! each j |> std/field:set(f, i: (7 * i + 3) + j * (4 + i * 2))
        | done |> capture { n: 0[i64] }
            ! as tally |> for(0..sieve_bits)
                ! each b |> std/field:test(f, i: b): marked |> if(marked == 0)
                    | then |> captured { n: tally.n + 1 }
            | captured result |> std/field:free(f)
                |> @L(l.limit, passes: l.passes + 1, acc: l.acc + result.n)
| expired e -> e

run(limit: pass_count): total |> std/io:print.ln("{{ total:d }}")
