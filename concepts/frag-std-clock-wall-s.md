---
type: belief
id: frag-std-clock-wall-s
provenance: introduced by beji-dispatcher session — first consumer needed wall time for webhook signature freshness (HMAC t=)
ts: 2026-11-28
---

# frag: std/clock:wall-s — the wall-clock spelling

RULED: `std/clock:wall-s() -> i64` returns unix-epoch seconds. It is the
only wall-clock read in the standard library.

`std/time:now()` is monotonic nanoseconds — documented "only meaningful as
one half of a difference." Protocol timestamps (webhook signature `t=`,
freshness windows) need the real clock, and nothing exposed it. First
consumer: beji-dispatcher (HMAC-SHA256 `t=<unix>,v1=<hex>` headers).

`std/clock` is a separate module rather than a `time.*` part: `time.kz`
sits at its 102-line pin and the wall refuses to widen it; a new module
carries its own baseline. `wall-s` is seconds-grain because every current
consumer signs at second precision; sub-second wall time can join the
module later without renaming this spelling.
