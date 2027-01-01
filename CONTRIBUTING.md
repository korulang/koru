# Contributing to Koru

**Tests are the spec.** What is legal — and what is rejected — lives in
`tests/regression/`, never in prose. There is no separate `SPEC.md` / `KORU.md`
/ `STATUS.md`; that is by design (see Challenge 003, "documentation without
prose": every falsifiable claim must be carried by a test, not a sentence).

Start here:

- **Operating doctrine** — `CLAUDE.md` (repo root) and the global one it inherits.
- **Toolchain orientation** — `skills/koru-toolchain/SKILL.md`.
- **Learn the language** — `koru-by-example.md`, `koru-tutorial.md` (both generated from passing tests).

Workflow:

1. **Pin the behavior as a test first.** A new feature or a bug both start as a
   test under `tests/regression/<CLUSTER>/<NNN_descriptive_name>/` — either
   `MUST_RUN` + `expected.txt`, or `MUST_ERROR` + `EXPECT` + `expected_error.txt`.
2. **Then make it green** (or pin it red if it's a known gap).
3. **Run the suite:** `./run_regression.sh --cache --parallel 8`.

## Tagged compiler releases

Stable source releases use annotated `vMAJOR.MINOR.PATCH` tags. Run
`scripts/test-release-tags.sh` to exercise the local guard. Install it from
the repository root if the active Git hooks directory has no pre-push
hook. If one already exists, integrate the check with that hook and pass
the same ref lines to both checks.

```sh
target=$(git config --path core.hooksPath || git rev-parse --git-path hooks)
test ! -e "$target/pre-push" && install -m 755 scripts/release-pre-push "$target/pre-push"
```

The guard checks the version declared in the tagged commit and rejects
renaming, moving or deleting release tags on push. It leaves branch pushes
and experiment tags alone. This is a local safeguard. Other clients and
GitHub API calls can bypass it.

1. Build from a clean checkout of the intended commit. Check the version,
   revision, Zig version and dirty flag with `koruc --build-info`. Run the
   relevant tests against that build and record their results.
2. Create an annotated tag on that exact commit with `git tag -a vX.Y.Z SHA
   -m "Koru X.Y.Z"`. Push only that tag with `git push origin refs/tags/vX.Y.Z`.
3. Verify the remote tag resolves to the tested SHA. Publish a GitHub
   release from the existing tag with build instructions and test scope.
   The npm packaging script is independent of source releases.
