# 020_levenshtein — language findings

Language-level defects and friction found while writing `input.kz` /
`input-myers.kz`, captured for triage. The two DEFECTS are compiler
bugs — both now pinned red in the suite:

- DEFECT 1 → `tests/regression/600_STDLIB/697_GRID/697_026_grid_read_in_arrow_body/`
  (red: `backend-exec`, `use of undeclared identifier 'g'`)
- DEFECT 2 → `tests/regression/320_CONTROL_FLOW/320_198_capture_unknown_after_arm/`
  (red: `expected-error-missing` — frontend accepts, no diagnostic)

The rest is grammar/dialect friction that may be intended but cost
real compile cycles.

## DEFECT 1 — grid read does not lower in `-> expr` tor bodies

VERIFIED 2026-11-24 with minimal repro (`/tmp/koru-defects/d1.kz`):

```kz
~import std/grid
~[unsafe(bounds)]std/grid:pool(g) { v: 0[i64] }
~pub tor cell { idx: usize } -> i64
~cell -> g[idx].v          // arrow body
```

`koruc` emits the value-materialization wrapper but leaves `g` a bare
identifier — Stage D fails:

```
output_emitted.zig:376:43: error: use of undeclared identifier 'g'
    return (if (@typeInfo(@TypeOf(g[idx].v)) == .pointer) ...
```

The same read inside a produce arm lowers fine
(`~cell = if(idx <= 1000000) | then -> g[idx].v | else -> 0`), as do
`stored` value expressions — so the grid-read lowering covers produce
arms and stored values but not the `-> expr` body position. Either the
arrow body should lower grid reads too, or the frontend should refuse
the spelling with a Koru diagnostic instead of emitting broken Zig.

## DEFECT 2 — wrong branch-arm name on `capture` is accepted, then the
produce is silently dropped

VERIFIED 2026-11-24 with minimal repro (`/tmp/koru-defects/d2.kz`):

```kz
~pub tor tot {} -> i64
~tot = capture { total: @as(i64, 0) }
    | as acc |> for(0..4)
        ! each i |> captured { total: acc.total + @as(i64, @intCast(i)) }
    | done r -> r.total      // WRONG arm name; capture's after-arm is | captured
```

`capture`'s transform (`koru_std/control.capture.kz`) only scans for a
`| captured` continuation; `| done` matches nothing and is **silently
dropped** — the emitted handler runs the for-loop, hits an empty block
where the after-read should be, and Zig rejects it:

```
output_emitted.zig:351:73: error: function with non-void return type 'i64' implicitly returns
```

Expected: a KORU diagnostic at the `| done` line — "capture has no
`done` arm; did you mean `captured`?" The transform sees the
continuation and discards it without checking the branch name.

## Friction 3 — `for` cannot be a `|>` chain step

`|> for(0..n) ! each i |> ...` is a stray-continuation error (KORU010).
Loop phases inside a tor body must each be their own tor
(dp-init / dp-sweep / dp-row decomposition). `for` CAN head a flow
and chain onward through its `| done` arm:

```kz
~tor two-loops {}
~two-loops = for(0..4) ! each i |> std/grid:stored { g[i].v: i }
    | done |> for(0..4) ! each i |> std/grid:stored { g[i].v: i }
```

Whether `for` should be allowed as a `|>` step is a grammar question;
the asymmetry (head + `| done` yes, mid-chain no) is what forces the
helper-tor decomposition everywhere.

## Friction 4 — calls are not expressions (KORU104), including inside
`stored`/`captured` values

`for(0..words-len())` refuses: bind `words-len(): nw` first. Same rule
blocks tor calls inside `std/grid:stored { ... }` value expressions —
which is why the Myers recurrence is five committed `stored` blocks per
text char instead of one expression with local temporaries. If a
`let`-like binding ever lands inside each-bodies this whole encoding
collapses to one stored block per char.

## Friction 5 — `.kz` vs `.k` dialect surface

`.kz` files need `~` on every Koru construct, `capture { }` takes bare
braces (parens form is retired), and the arm spellings differ from
`.k` (`| as` / `| captured` / `| done`, `| each` vs `! each`). Nothing
documents the mapping in one place; it took reading
`koru_std/control.capture.kz` and `tests/benchmarks/*/task.kz` to
recover. A dialect-cheat-sheet comment or doc would pay for itself.

## Verified working (capabilities that made this possible)

- `[unsafe(bounds)]` on both `std/grid:pool` and `std/grid:new` —
  waived the index floor by name; DP inner loop went 143ms → 81ms
  (the `@panic` edge blocks vectorisation, per 697_008's own numbers).
- Grid reads inside `std/grid:stored` value expressions, combined with
  `@min`, `@intFromBool`, and bitwise `& | ^ <<` / `^ -1` — the whole
  Myers recurrence and the DP cell fit in single stored blocks.
- Multi-field `stored` blocks; `for ... | done |> for ...` chaining;
  `~proc|zig` module state via `$mod`; `std/benchmarking:run` driving
  `! pass` with per-pass `std/time` samples for the CSV protocol.

## Harness note (mine, not the language)

`run_ms`/`warmup_ms` below 1000 truncate to 0 seconds
(`@divTrunc(ms, 1000)`), `benchmarking:run` performs zero passes, and
`stat-report` divides by zero → `nan,0,inf,0,0,<sum>`. run.sh should
reject sub-second budgets.
