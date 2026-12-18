---
type: belief
id: frag-a-midchain-if-step-arm-produce-exits-the-tor
ts: 2026-12-05
provenance: 2026-12-05 — http_router_parse port debug; matched count oracle-exact while ck silently wrong
---

# A produce inside a mid-chain `|> if` step's arm exits the enclosing tor — following `|>` steps never run

A `|> if(cond)` used as a mid-chain step looks like a conditional whose arms
yield a value the chain discards. When an arm ends in a produce (`-> 0`, or a
call followed by `-> 0`), that produce is a **tor return**, not an arm-local
value: every `|>` step after the if-step is unreachable. The failure is silent
when arms end via call+produce (`tor(): _ -> 0`) — the file parses clean and
the continuation simply never executes. Arms ending in a bare `-> 0` are
caught earlier by KORU010 ("stray continuation line"). Side effects *before*
the produce inside the arm still commit, which makes the skip look like a
partial success — in http_router_parse the route-id store and matched
increment fired while header/query hashing and the checksum tail silently
never ran.

The ruling: conditional mid-chain work that must not return belongs in an
if-led tor invoked as `name(): _` — the produce happens inside the callee and
the call site discards it. Never put a produce-terminated arm inside a
mid-chain if-step that has surviving continuations.

Open question: is produce-in-arm *intended* to be a tor return (produce =
return everywhere), or should arm produces in if-step position yield the
step's value and let the chain continue? Today's behavior says return; if a
future ruling says step-value, ports written to this frag's workaround stay
correct either way.
