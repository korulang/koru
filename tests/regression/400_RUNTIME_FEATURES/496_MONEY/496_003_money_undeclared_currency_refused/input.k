// currency atoms are verified against the ISO 4217 declaration set.
import std/io
import std/money

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/money:add(visitor-landing -> sampler-ordered) {
    "valence": "earns",
    "amount": 129.0,
    "currency": "KR",
    "provenance": "guessed",
    "source": "undeclared currency probe",
    "declared": "2026-11-30"
}
