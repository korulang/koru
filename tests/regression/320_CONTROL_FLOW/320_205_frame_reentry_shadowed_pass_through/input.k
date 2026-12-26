// PIN: union-frame mutual group where a reentry arg's value text equals the
// target's param name but the local is a BODY-COMPUTED binding, not the
// frame slot — `tag` is computed by idv in aa's arm, then `bb(n: 0,
// tag: tag)` must still STORE frame.tag. The shared-var pass-through skip
// (`tag: tag` → no store) is only sound when caller and frame share
// storage; in frame mode the store IS the cross-arm channel, so skipping
// it left frame.tag undefined and bb's arm read garbage (the x25519_dh
// all-zero hash defect: pkstepN's computed `sel` fed `pkcp(sel, pass)`).
import std/io

pub tor idv { v: i64 } -> i64
idv -> v

pub tor aa { n: i64 } -> i64

pub tor bb { n: i64, tag: i64 } -> i64

aa = if(n <= 0)
| then -> 0
| else
    |> idv(v: n * 10): tag
    |> bb(n: 0, tag): r -> r

bb = if(n <= 0)
| then -> tag
| else |> aa(n: n - 1): v -> v

aa(n: 3): r |> std/io:print.ln("{{ r:d }}")
