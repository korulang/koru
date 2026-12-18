// alarm_after_days is a positive finite number; zero cannot alarm after silence.
import std/io
import std/silence

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/silence:add(visitor-landing -> sampler-ordered) {
    "expected_rate": "at least 1 per 100 landing sessions",
    "alarm_after_days": 0,
    "provenance": "guessed",
    "source": "bad threshold probe",
    "declared": "2026-11-30"
}
