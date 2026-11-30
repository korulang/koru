// Recursive effect forwarding: the implementation re-enters its own tor in
// tail position, forwards the inner `! token` stream unchanged to its own
// effect arm, and forwards `| done` unchanged. This must lower as a compiler
// pipeline output — never overflow the backend emitter stack before the source
// program is judged.

pub tor scan { i: i64, n: i64 }
! token i64
| done

scan = if(i >= n)
| then => done
| else |> scan(i: i + 1, n)
    ! token t |> token(t)
    | done => done
