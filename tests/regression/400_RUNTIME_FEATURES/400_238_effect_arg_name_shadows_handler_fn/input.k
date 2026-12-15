// PINS: a `! <branch>` arm lowers to `fn <branch>` inside the Handlers
// struct; an effectful call inside that arm whose ARG is named the same as
// the branch used to emit `const <branch>` in the fn body — Zig "local
// constant shadows declaration of '<branch>'" (surfaced by koru-rive:
// kr/rive:ops's `frame:` arg under libs/canvas:frames' `! frame` arm).
// The member fn's name must join zig_scope_bindings so the arg binding
// site-unique-renames and the spliced body follows. The guarded sibling
// arm forces the Handlers_* lowering (no inline splice) per 400_209.
import std/io

pub tor frames {}
! frame i64

proc frames|zig {
    var i: i64 = 0;
    while (i < 3) : (i += 1) {
        frame(i * 10);
    }
}

pub tor take { frame: i64 }
! tick i64

proc take|zig {
    tick(frame);
}

frames()
! frame v when v == 0 |> std/io:print.ln("first")
! frame v |> take(frame: v)
    ! tick t |> std/io:print.ln("{{ t:d }}")
