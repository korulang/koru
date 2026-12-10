// PINS: two CROSS-MODULE claims in one module, each head-calling an
// effectful tor with a CAPTURE-carryING `!` arm — the arm bodies reference
// `fd`, bound at the impl site but not by the arm, so emitHandlersStruct
// takes the use_caps path and emits a module-level `__HandlersCaps_*`
// factory per site. A fixed "Handlers_xm" name made every site emit the
// same `__HandlersCaps_xm` — duplicate container member, backend refusal.
// The synthesized name must be module-unique like Handlers_sf/Handlers_{d}.
import std/io
import app/lib/hook
import app/lib/cable

app/lib/hook:closed = app/lib/cable:dropped(fd)
    ! gone g |> std/io:print.ln("gone {{ g:d }} fd={{ fd:d }}")
    | ok |> _

app/lib/hook:closed-b = app/lib/cable:dropped(fd)
    ! gone g |> std/io:print.ln("gone-b {{ g:d }} fd={{ fd:d }}")
    | ok |> _

app/lib/hook:closed(fd: 9)
app/lib/hook:closed-b(fd: 4)
