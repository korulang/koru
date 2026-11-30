import std/io
import std/weights

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/weights:add(visitor-landing -> sampler-ordered) {
    "weight": 1.2,
    "provenance": "guessed",
    "source": "out of range probe",
    "declared": "2026-11-29"
}
