// std/silence rows harvest into silence_table.txt, keyed by canonical
// tor->branch, with schema columns plus canonical raw JSON.
import std/io
import std/silence

pub tor visitor-landing {}
| sampler-ordered f64
| bounced f64

visitor-landing => sampler-ordered 0.045

std/silence:add(visitor-landing -> sampler-ordered) {
    "expected_rate": "at least 1 per 100 landing sessions",
    "alarm_after_days": 7,
    "provenance": "guessed",
    "source": "derived from 0.045 conversion prior",
    "declared": "2026-11-30",
    "next": "sampler-experience"
}

std/io:print.ln("compiled")
