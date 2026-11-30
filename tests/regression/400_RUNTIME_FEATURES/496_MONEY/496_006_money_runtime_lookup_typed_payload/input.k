// runtime lookup reads money_table.txt beside the executable and returns the
// typed payload for static and evaluated transition keys.
import std/io
import std/money

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/money:add(visitor-landing -> sampler-ordered) {
    "valence": "earns",
    "amount": 129.0,
    "currency": "NOK",
    "provenance": "guessed",
    "source": "129 kr sampler price invented for the drill sketch",
    "declared": "2026-11-30",
    "next": "sampler-experience"
}

std/money(visitor-landing -> sampler-ordered)
| row { valence, amount, currency, provenance, source, declared, raw } |> std/io:print.ln("{{ valence:s }} {{ amount:f }} {{ currency:s }} {{ provenance:s }}")
| not-found |> std/io:print.ln("STATIC-MISS")

std/money:key(tor: "visitor-landing", branch: "sampler-ordered"): key
|> std/money:lookup(key)
| row { valence, amount, currency, provenance, source, declared, raw } |> std/io:print.ln("{{ valence:s }} {{ amount:f }} {{ currency:s }} {{ source:s }}")
| not-found |> std/io:print.ln("DYNAMIC-MISS")

std/money(visitor-landing -> bounced)
| row { valence, amount, currency, provenance, source, declared, raw } |> std/io:print.ln("UNEXPECTED")
| not-found |> std/io:print.ln("MISS")
