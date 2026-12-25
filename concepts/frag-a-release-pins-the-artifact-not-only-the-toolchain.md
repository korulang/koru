---
type: belief
id: frag-a-release-pins-the-artifact-not-only-the-toolchain
provenance: created 2026-12-25 after std/signal was found announced on korulang.org (post + interactive lab + video) while its module existed only in unversioned workspaces
ts: 2026-12-25
---

# A release pins the artifact, not only the toolchain

The std/signal lab README pinned the *compiler*: "Koru `recwar/collapse-land`
· `e9a07c12`". It did not pin the *module under demonstration*. `signal.kz`
(1,541 lines, ~75 primitives) was never committed to koru — it lived in
`~/armored-rail/signal-lab/` (not a git repo) with byte-identical downstream
copies in `/tmp/kr-ws` worktrees and `korulang_org/scripts/signal-article/`.
Three identical copies is not provenance; it is redundancy without a source
of truth. `/tmp` cleaning or `armored-rail` drifting would have silently
changed or destroyed the thing the video shows.

The ruling: when a release announces a runnable artifact — a library, a
tool, a demo — the artifact itself must have a committed home *before* the
announcement ships. Pinning the environment (compiler commit, dataset hash,
image tag) identifies the stage; it does not preserve the play. A pin
without the artifact is a citation to a measurement nobody can re-run.

This is the same class as `frag-a-header-citing-a-pin-is-a-measurement-at-
write-time`, one level up: that frag governs claims *about* the repo; this
governs claims *to the public*. A published demo is the strongest claim the
project makes, and it was the least pinned thing in it.

Mechanism that permitted it: the film pipeline consumed the module through
`SIGNAL_MODULE` → copy into a scratch `koru_std` at record time. The env-var
indirection meant the build never required the file to exist in git, so
nothing ever forced the commit. Any pipeline step that accepts an artifact
by path instead of by revision will reproduce this failure.

Open questions: does the rule bind only runnable artifacts, or any published
claim's evidence (data, renders, recordings)? Where do experimental-but-
released surfaces canonically live — a `std/` branch, `probes/`, or a
versioned lab repo? `armored-rail` itself remains unversioned; whether the
whole workspace should be a repo is undecided.
