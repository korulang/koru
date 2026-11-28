// Pins: a splice path ending at a composite node renders it as JSON —
// `{{ u.rec.flights }}` renders the whole array (previously a null-unwrap
// PANIC in resolveBoundPath). Indexed (`flights[0].x`) and projection
// (`flights[*].x") splices pass through VERBATIM as literal text — no
// resolution, no refusal — the pin makes the current surface lie visible
// so its fix has a target.
import std/io
import std/bridge
import std/runtime

tor probe { path: string }
| found { id: string, rec: string }
| absent string
proc probe|zig {
    _ = path;
    return .{ .found = .{ .id = "r1", .rec = "{\"flights\":[{\"flight_number\":\"HAT156\",\"date\":\"2024-05-17\"},{\"flight_number\":\"HAT021\",\"date\":\"2024-05-18\"}],\"cabin\":\"economy\"}" } };
}

tor echo { text: string }
proc echo|zig {
    @import("std").debug.print("echo: {s}\n", .{text});
}

std/runtime:register(scope: "binds") {
    probe(1)
    echo(1)
}

tor attempt { br: *std/bridge:Bridge<session>, label: string, src: string }
attempt = std/bridge:run(br, source: src)
| result r |> std/io:print.ln("{{ label:s }}: result")
| error runerr |> std/bridge:error-decode(e: runerr)
    | validation-error v |> std/io:print.ln("{{ label:s }}: invalid {{ v:s }}")
    | event-denied ev |> std/io:print.ln("{{ label:s }}: denied {{ ev:s }}")
    | parse-error p |> std/io:print.ln("{{ label:s }}: parse {{ p.message:s }}")
    | shape-error sh |> std/io:print.ln("{{ label:s }}: shape {{ sh.message:s }}")
    | dispatch-error e |> std/io:print.ln("{{ label:s }}: dispatch {{ e.message:s }}")
    | exhausted _ |> std/io:print.ln("{{ label:s }}: exhausted")
    | scope-not-found s2 |> std/io:print.ln("{{ label:s }}: noscope")
| residue _ |> std/io:print.ln("{{ label:s }}: residue")
| unhandled-branch ub |> std/io:print.ln("{{ label:s }}: unhandled")

std/bridge:create(scope: "binds", id: "s1"): br
    |> attempt(br, label: "whole", src: "probe(path: \"x\") | found u |> echo(text: \"{{ u.rec.flights }}\")")
    |> attempt(br, label: "indexed", src: "probe(path: \"x\") | found u |> echo(text: \"{{ u.rec.flights[0].flight_number }}\")")
    |> attempt(br, label: "star", src: "probe(path: \"x\") | found u |> echo(text: \"{{ u.rec.flights[*].flight_number }}\")")
