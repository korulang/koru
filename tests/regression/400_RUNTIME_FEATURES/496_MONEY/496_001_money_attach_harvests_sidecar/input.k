// std/money rows harvest into money_table.txt, keyed by canonical tor->branch,
// with schema columns plus canonical raw JSON preserving extension fields.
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

std/io:print.ln("compiled")
