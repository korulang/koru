// Copied control shape from green 491_001_skills_emit_list_and_dump; the skill
// block is verbatim, with only the observational print wrapped for the mirror.
import std/io
import std/skills

std/skills:new(booking) {
    # booking

    Book flights through the upstream API. Retry once on failure;
    the upstream expires tokens after 20 minutes.
}

pub tor run {}
run = std/io:print.ln("compiled")
