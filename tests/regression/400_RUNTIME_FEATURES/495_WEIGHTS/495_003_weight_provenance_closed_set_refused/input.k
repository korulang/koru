import std/io
import std/weights

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/weights:add(visitor-landing -> sampler-ordered) {
    "weight": 0.045,
    "provenance": "vibes",
    "source": "closed-set probe",
    "declared": "2026-11-29"
}
