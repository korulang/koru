// Module-resident mirror body copied from green 400_RUNTIME_FEATURES/495_WEIGHTS/495_006_weight_runtime_lookup_typed_payload.
import std/io
import std/weights

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/weights:add(visitor-landing -> sampler-ordered) {
    "weight": 0.045,
    "provenance": "guessed",
    "source": "round-number cold-traffic sampler conversion prior; no venture evidence yet",
    "declared": "2026-11-29",
    "next": "sampler-experience"
}

std/weights(visitor-landing -> sampler-ordered)
| row { weight, provenance, source, declared, raw } |> std/io:print.ln("{{ provenance:s }} {{ weight:f }} {{ declared:s }}")
| not-found |> std/io:print.ln("STATIC-MISS")

std/weights:key(tor: "visitor-landing", branch: "sampler-ordered"): key
|> std/weights:lookup(key)
| row { weight, provenance, source, declared, raw } |> std/io:print.ln("{{ provenance:s }} {{ weight:f }} {{ source:s }}")
| not-found |> std/io:print.ln("DYNAMIC-MISS")

std/weights(visitor-landing -> bounced)
| row { weight, provenance, source, declared, raw } |> std/io:print.ln("UNEXPECTED")
| not-found |> std/io:print.ln("MISS")
