# App — first-class application compositions

**Status:** proposal — design conversation 2026-12-02 (Lars + Devin).
Not ruled. Substrate claims below are measured against the tree; the
construct itself is not built.

## The claim

An **app** is a named composition of components. Each component owns a
pump — its own poll loop, its own thread — and the *thread never appears
in the consuming surface*. Components communicate over `std/channel`.
The app supervises them under one fate: a component's terminal arm
drains the app, process exit is app death.

This is the "parallel scope surface" `koru_std/threading.kz` was preserved
for: threading is not dubious as a mechanism, it is dubious as a
first-class language concept. `worker.spawn` leaks because the consumer
gets a handle — lifetime, join, detach become the author's problem. The
app construct inverts it: components are declared, the runtime owns
spawn/join/lifetime internally. Same boundary as `SSL_read` never
appearing to a `websocket:client` user.

## Substrate (measured this session)

| Mechanism | State | What it gives the app |
|---|---|---|
| `std/channel` (`koru_std/channel.kz`, `docs/CHANNEL.md`) | ruled + implemented, 18 `699_CHANNEL` pins green | the communication fabric: bounded MPMC, multi-kind `{ kind: Proto }` bodies, `!`-arm joins statically enumerable, `step`/`live`/`wait` pump verbs — a channel IS a pump participant |
| `std/rings` (`koru_std/rings*.kz`) | implemented, `320_090` + `320_101`–`109` | Vyukov lock-free MPMC underneath channels |
| `std/pump` (`koru_std/pump*.kz`) | implemented | the scheduler: `create`/`run`, union `poll()` per all-idle pass, `wait` interest vocabulary (`i32` fd / `i128` ns / `{fd,wait_ns}`) |
| threads↔pump bridge | **measured 2026-12-02** — `orisha/examples/app-channel`: a deadline ticker fired 128 ticks over ~4min with ZERO http traffic; union poll's `i128` interest woke every pass. Channel send from orisha worker threads reaches pump consumers | a participant with thread-arriving work returns `-> i32` naming an eventfd; cross-thread wakes land in the union poll |
| `std/threading` (`koru_std/threading.kz`) | DUBIOUS as surface (ruled 2026-10-23) | the cross-thread plane — internal plumbing only |
| `orisha/pump` (`orisha/lib/pump*.kz`) | implemented | HTTP participant; `pump.conn` already hides accept/pusher/worker threads behind `orisha/pump:run` — consumers never see them |
| `koru/fly:config` | implemented (korulang-site) | the deploy description already lives in the `.k` file — the app is already half a deployable |

`examples/pump-tui/main.k` is the existence proof for composition: an
Orisha HTTP server and a vaxis TUI as two `std/pump` participants, one
process, `q` retires both — shared fate demonstrated today.

## The construct (proposal)

`orisha:app(name)` — or `std/app`, open question (below) — declares
components. A component is one of:

- a **pump participant set** (today's shape: `orisha:serve`, a channel
  drain, a TUI), or
- a **blocking-domain owner** — a component whose loop legitimately
  blocks (Discord gateway `recv.timeout` + `SSL_read`), which the
  runtime parks on its own pump/thread. Blocking is a component
  *shape*, not a violation.

Configurable per component: worker count (Orisha conn workers exist
today via `ORISHA_WORKERS`; the app surface would declare it), channel
capacities, restart policy.

**Fate:** hard by default — any component's terminal arm drains the
app. Supervised restart (runtime restarts just the failed component) is
a per-component *declaration*, never ambient — a Discord gateway
reconnect is routine; a route handler dying is not.

## First tenant: the Beji Discord bot

`beji-dispatcher/discord.k` (`gw-cycle`, verified live) becomes a
component owning a blocking gateway loop on its own pump. It talks to
the HTTP side over a `std/channel` — routing events, stats, whatever
the site wants to expose. Deployed inside the `korulang-site` image on
fly.io: `min_machines_running: 1` (Lars ruled always-on acceptable —
crawlers keep it warm anyway).

This is explicitly a technology push, not a cost play: the first
production app with heterogeneous components sharing one fate.

## Locked decisions (Lars, 2026-12-02)

- **Primitive name: `std/pump:spawn(name)`** — not `thread`/`worker`/`new`.
  `run` = drive on the calling context (blocking); `spawn` = register a
  concurrent resident and return. `spawn` is already Koru's word for
  minting concurrent residents (`std/node:spawn` precedent) — names the
  action, not the mechanism. `worker` rejected: collides with orisha's
  conn-worker vocabulary.
- **`std/app` lives in koru_std**, not orisha — the construct isn't
  HTTP-specific; orisha consumes it like `std/pump`.
- **Two component shapes:** pump-participant sets (cooperative) and
  blocking-flow owners (own spawned context; the entry wrapped as a
  `pub tor`, terminal arms = fate signals — no step/live/wait rewrite,
  no nonblocking TLS needed).
- **Fate:** hard default — any component terminal arm drains the app;
  per-component restart policy is an explicit declaration.
- **Build order:** `std/pump:spawn` transform FIRST (sibling to
  `pump:run` in `koru_std/pump.*.kz`, emitting `std.Thread.spawn`
  around the existing `__pump_run_<name>` driver), provable in
  `orisha/examples/app-channel` with the ticker; `std/app` decl second.
- **First tenant:** `discord.k` entry wrapped as `pub tor discord:main`
  → spawned component → `route-message` already live-verified → Beji
  inbox. Deploy target: inside `korulang-site` image, `min_machines_running: 1`.

## Open questions

- **Where `app` lives:** Orisha vocabulary (`orisha:app`) vs stdlib
  (`std/app`) consumed by Orisha. Lean: stdlib — `cell`/`node`/`fleet`
  are already circling the same idea there, and the construct is not
  HTTP-specific.
- **Cross-thread channel delivery:** MPMC rings suggest it, the eventfd
  bridge is documented — is it implemented end-to-end? First compile
  probe.
- **Worker-count semantics:** per-component pools vs app-wide pool.
- **Component contract:** is a blocking-domain owner a distinct decl
  kind, or does every component declare pump verbs and the runtime
  detects blocking? (Lean: explicit — honesty over inference.)
- **Blocking-domain owner, measured 2026-12-02:** `koru-libs/websocket`
  `Client` carries `fd: c_int` internally and `recv.timeout` is
  SO_RCVTIMEO-based — but no `client.fileno` tor is exposed, and
  partial TLS records under a bounded timeout are untested. No blessed
  "run this Koru flow on its own thread" exists: `std/threading`'s
  `worker.spawn` takes raw `*const fn` pointers, not tors; `std/node`/
  `cell` are custody abstractions, not thread spawners; `control.for`'s
  `__koru_par_` threads are internal to parallel-for. The discord
  component therefore needs EITHER a nonblocking websocket drive
  (koru-libs work) OR the app construct itself spawning per-component
  pumps — which is the design question this doc exists to answer.
