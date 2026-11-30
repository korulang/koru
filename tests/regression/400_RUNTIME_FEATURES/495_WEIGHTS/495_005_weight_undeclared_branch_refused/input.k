import std/io
import std/weights

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/weights:add(visitor-landing -> exploded) {
    "weight": 0.045,
    "provenance": "guessed",
    "source": "undeclared branch probe",
    "declared": "2026-11-29"
}
