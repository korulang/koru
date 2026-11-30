// a silence row names one verified transition; an undeclared branch refuses.
import std/io
import std/silence

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/silence:add(visitor-landing -> exploded) {
    "expected_rate": "at least 1 per 100 landing sessions",
    "alarm_after_days": 7,
    "provenance": "guessed",
    "source": "undeclared branch probe",
    "declared": "2026-11-30"
}
