import std/cli
import std/io

std/cli:flag(verbose) {
    "type": "boolean",
    "short": "v",
    "description": "chatter"
}

std/cli:flag(output) {
    "type": "string",
    "required": true,
    "description": "write here"
}

std/cli:command(run) {
    "description": "run the thing",
    "subcommands": ["check", "fire"]
}

pub tor run {}
run = std/cli()
| run { subcommand, file: string, verbose } |> std/io:print.ln("run {{ subcommand:s }} {{ file:s }} v={{ verbose:any }}")
| build |> std/io:print.ln("build")
| usage { message } |> std/io:print.ln("usage: {{ message:s }}")
| help text |> std/io:print.ln("{{ text:s }}")
