// PIN (aspirational, red): `=>` branch yield inside a REGULAR branched
// call's arm within a `= chain` impl. 400_135 pins this shape for EFFECT
// subflow arms (`! ask`); the same yield inside an ordinary `| branch`
// arm of a value-returning call reports KORU022 "branch must be handled
// but no continuation found" — the outer tor's branches read unhandled
// even though every arm terminates in `=> dst`. Surfaced by
// beji-dispatcher's deliver-one (post-event | status => delivered).

pub tor pick { x: i64 }
| yes i64
| no

pub tor inner { x: i64 }
| up i64
| down

inner =
    pick(x: x)
    | yes v => up v
    | no => down

inner(x: 1)
| up r |> _
| down |> _
