---
type: belief
id: frag-sibling-builds-share-fixed-name-artifacts
provenance: 2026-12-12 — koru-rive fleet, third instance of the shared-mutable-state concurrency class (after backend-cache Fail 6 and t13w's sibling-flow report)
ts: 2026-12-12
---

# Per-directory build artifacts are shared mutable state (belief)

`koruc build` emits per-invocation artifacts under **fixed filenames in the
output directory** — `dirname(output)`, which is the input file's directory
by default but diverges under `-o <dir>/<name>.zig` emit mode: `program.ast.json`,
`output_emitted.zig`, `compiler_env.json`, `backend_output_emitted.zig`,
`build_backend.zig`, `build.zig`, `backend.zig`. The names are stable because the backend build
and emitters reference them by literal path — which means the scratch space
is scoped to the *directory*, not the *invocation*. Two concurrent builds on
sibling `.k`/`.kz` files in one directory overwrite each other's build
inputs mid-pipeline; the loser compiles a foreign program.

Measured 2026-12-12: a trivial `hello.k` build racing a spike3 gate build in
one worktree produced a **byte-identical spike3 exe** (md5 match), its log
showing the spike3 scene loader's output. Serial rebuild of the same file in
the same directory was clean — the contamination requires concurrency, not
sibling presence. The tell that separates it from a module/import bug: the
declaration surface (`koruc <file> glance`) is clean while the emitted exe
is foreign — the merge happens in the file layer, below the AST.

Same family as `frag-a-backend-cache-keyed-on-mtime-can-serve-poison` Fail
6: shared mutable state + concurrent processes = corruption. The fix there
was atomic publish + serve-time validation; here the artifacts are build
*inputs* consumed over a ~60s window, so atomic rename cannot help — the
only correct fix is mutual exclusion. Landed as a per-realpath'd-build-dir
`flock(2)` in the backend cache dir (never in the user's tree), auto-release
on process death. The lock domain is the *output* dir — the dir the artifacts
actually share — not the input dir: keying on the input left `-o` emit builds
in different source dirs writing one output dir unserialized, and
over-serialized same-input builds aimed at different outputs.

The discipline: **before calling a directory "the project's build area",
ask whether two invocations can be inside it at once.** Any fixed-name
mutable artifact a build writes is shared state; either isolate it per
invocation or exclude concurrent access. And the verification trap this
almost shipped: the lock's `defer` sat inside an `if`-block scope and
released the instant it was taken — a fix that compiled, ran, and protected
nothing. Serialization fixes must be verified by *observing the second
process wait*, not by the first process succeeding.

Audit sweep 2026-12-12 (same day, `audit/shared-state`): the per-directory
lock closed the input-dir surface, and the remaining shared-state sites
resolved to two more instances of the same class — the mint store
(`~/.koru/mints/<name>/backend`) published its binary with a bare
`copyFile`, so a concurrent `compiler:use` could serve a half-written
backend whose sha is only pinned when the user asks; now tmp+rename. And a
hardcoded `/tmp/koru_cmd.zig` scratch path in the MVP command-continuation
emit — two invocations shared one file; now uniquely named. Reported but
unfixed: `output_emitted.md` is a cwd-relative fixed name in doc-emit mode —
litter by design, low exploitability, changing it alters user-facing
behavior for a niche path.

## Related

- `frag-a-backend-cache-keyed-on-mtime-can-serve-poison` — Fail 6, the
  cache-side instance of the same class.
- `frag-a-stale-binary-lies-like-a-compiler-bug` — the sibling family:
  artifacts that must agree with no enforcement between them.
