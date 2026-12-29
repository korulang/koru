import std/io
import std/build
import std/target
import std/deps

std/target:target(idle) { "emitter": "emit-object", "command": ["never-run-this-compiler"] }
std/deps:requires.system { "variant": "idle", "name": "never-install-this", "check": "false" }

pub tor ping { x: i32 } -> i32
proc ping|zig { return x + 1; }
proc ping|zig[alt] { return x + 100; }
proc ping|idle { This must stay idle. }

pub tor pong { x: i32 } -> i32
proc pong|zig { return x + 2; }
proc pong|zig[alt] { return x + 200; }

[build(fast)]std/build:variants {
    "input:ping": ["missing", "zig[alt]", "zig"],
    "*": ["idle", "zig[global]", "zig"]
}

[build(fast)]std/build:variants {
    "input:*": ["zig[alt]"],
    "input:pong": "zig"
}

ping(x: 41): a |> std/io:print.ln("ping {{a:d}}")
ping|zig(x: 41): b |> std/io:print.ln("reference {{b:d}}")
pong(x: 41): c |> std/io:print.ln("pong {{c:d}}")

pub tor third { x: i32 } -> i32
proc third|zig { return x; }
proc third|zig[alt] { return x + 300; }
third(x: 41): d |> std/io:print.ln("module {{d:d}}")

pub tor fourth { x: i32 } -> i32
proc fourth|zig { return x; }
proc fourth|zig[global] { return x + 400; }
fourth(x: 41): e |> std/io:print.ln("global {{e:d}}")
