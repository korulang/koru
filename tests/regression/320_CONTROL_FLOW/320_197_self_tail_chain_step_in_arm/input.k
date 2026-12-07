// Pins self-tail reentry for a self-call that is NOT the arm's direct step:
// `| some text |> observe(text) |> self()` — a sequential chain step inside
// a call-result arm, preceded by a plain tor invocation, whose children
// variant-forward the result (`| again => again | stop => stop`). Detection
// (flowContainsSelfTailForward) counts this site and wraps the handler in
// `__koru_self_loop: while (true)`; the void-chain simple-step emission path
// must lower the self-call to reassign+continue like the arm-step checkpoint
// (320_150) does — a raw nested handler() call leaves the loop label
// unreferenced and Zig rejects the emit (unused while loop label). The
// preceding step must be a PLAIN tor call: a template invocation (print.ln)
// bails to emitContinuationBody, which always carried the checkpoint, and
// the repro routes around the hole it means to pin. Kopium's drain loops
// (tau-agent.k drain-injected-guides, drain) are exactly this shape: flush
// one item, recurse to drain more.
import std/rings
import std/io

std/rings:new(feed, capacity: 4) { value: u64 }

pub tor observe { text: u64 }
observe = std/io:print.ln("{{ text:d }}")

pub tor drain-guides { }
| again
| stop

drain-guides = std/rings:dequeue(feed)
| some text |> observe(text) |> drain-guides()
    | again => again
    | stop => stop
| none => stop

drain-guides()
| again |> std/io:print.ln("again")
| stop |> std/io:print.ln("stop")
