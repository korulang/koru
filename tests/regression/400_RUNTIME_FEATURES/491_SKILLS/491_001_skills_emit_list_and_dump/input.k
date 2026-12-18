// TEST: std/skills — a module's teaching surface is retrievable by the toolchain.
//
// Pins the emit surface: `koruc program.k skills` lists registered skill
// names; `koruc program.k skills <name>` dumps that skill's prose. The
// compile-time transform validates the block (named, non-empty) and
// dissolves — retrieval is the feature, species honesty is the design.

import std/io
import std/skills

std/skills:new(booking) {
    # booking

    Book flights through the upstream API. Retry once on failure;
    the upstream expires tokens after 20 minutes.
}

std/io:print.ln("compiled")
