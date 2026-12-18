import std/build
import std/io
import std/target
import std/deps

std/target:target(idle) { "emitter": "emit-object", "command": ["never-run-this-compiler"] }
std/deps:requires.system { "variant": "idle", "name": "never-install-this", "check": "false" }

pub tor ping { x: i32 } -> i32
proc ping|zig { return x + 1; }
proc ping|zig[alt] { return x + 100; }
proc ping|idle { This should never require a compiler. }
proc ping|c { This must not be sent to cc. }

[build(fast)]std/build:variants {
    "input:ping": "zig[alt]"
}
| configured _ |> _
| skipped _ |> _
| invalid-event _ |> _

ping(x: 41): actual |> std/io:print.ln("selected {{actual:d}}")
// Probe the reference separately, as a differential harness would.
ping|zig(x: 41): reference |> std/io:print.ln("reference {{reference:d}}")
