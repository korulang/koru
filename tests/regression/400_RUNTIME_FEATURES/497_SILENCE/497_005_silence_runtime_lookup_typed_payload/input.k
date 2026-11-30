// runtime lookup reads silence_table.txt beside the executable and returns
// the typed payload for static and evaluated transition keys.
import std/io
import std/silence

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/silence:add(visitor-landing -> sampler-ordered) {
    "expected_rate": "at least 1 per 100 landing sessions",
    "alarm_after_days": 7,
    "provenance": "guessed",
    "source": "derived from 0.045 conversion prior",
    "declared": "2026-11-30",
    "next": "sampler-experience"
}

std/silence(visitor-landing -> sampler-ordered)
| row { expected_rate, alarm_after_days, provenance, source, declared, raw } |> std/io:print.ln("{{ expected_rate:s }} {{ alarm_after_days:f }} {{ provenance:s }}")
| not-found |> std/io:print.ln("STATIC-MISS")

std/silence:key(tor: "visitor-landing", branch: "sampler-ordered"): key
|> std/silence:lookup(key)
| row { expected_rate, alarm_after_days, provenance, source, declared, raw } |> std/io:print.ln("{{ alarm_after_days:f }} {{ source:s }}")
| not-found |> std/io:print.ln("DYNAMIC-MISS")

std/silence(visitor-landing -> bounced)
| row { expected_rate, alarm_after_days, provenance, source, declared, raw } |> std/io:print.ln("UNEXPECTED")
| not-found |> std/io:print.ln("MISS")
