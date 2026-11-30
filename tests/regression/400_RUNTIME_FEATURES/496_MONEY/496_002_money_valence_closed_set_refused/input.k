// valence is a closed set: earns or costs; vocabulary drift refuses.
import std/io
import std/money

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/money:add(visitor-landing -> sampler-ordered) {
    "valence": "burns",
    "amount": 129.0,
    "currency": "NOK",
    "provenance": "guessed",
    "source": "closed-set probe",
    "declared": "2026-11-30"
}
