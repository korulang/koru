# W1 custody-aware ordinal adapter — design probe (scratch)

Measured tree: clean detached worktree `/tmp/koru-w1-custody-adapter` at
membrane-substrate HEAD `a28fe32b3` (`perf: strip debug instrumentation from
cow emission`). The owned checkout `/Users/larsde/src/koru-membrane-substrate`
is not the implementation surface: it has 34 staged tracked files plus one
untracked regression directory. `/tmp/koru-ms-head` matches committed HEAD for
the key runtime/interpreter files and is the Aburo smoke substrate.

## Exists at committed membrane-substrate HEAD

- `TypedInputRow`, `TypedEventDispatchFn`, `OrdinalDispatchFn`,
  `StreamingOrdinalDispatchFn`: `koru_std/interpreter.contracts.kz`.
- Generated ordinal dispatch: `koru_std/runtime.kz` (this branch has not yet
  split dispatchgen); `std/runtime:invoke-ordinal` lives in
  `koru_std/runtime.scopeverbs.kz` here.
- Scope metadata: `events_fn` (ordinal -> event name), `input_fn` (field
  names/types/phantoms), creates/discharges spec fns, branch fns.
- Bridge custody organ: `Bridge.pool`; wire path parses/evaluates AST
  invocations, `assertHandlesHeld` before dispatch, then
  `recordDispatchObligations` after dispatch.
- Handle identity at this HEAD is the opaque string resource token. The newer
  `ref_id`/runtime-identity machinery exists in `recwar/collapse-land` but is
  absent here. W1 on membrane-substrate must therefore use pool token strings
  as bridge-ref identity unless a separate port is commissioned.
- Generated typed-row input currently admits integer fields only and returns
  plain-int/empty payloads only. Ordinary AST dispatch already knows how to
  resolve pointer inputs through `resolveDispatchResource` and mint pointer
  outputs through `registerDispatchResource`.

## Measured gap

Raw `invoke-ordinal` is numeric transport only. It invokes the generated
`OrdinalDispatchFn` directly, never installs the bridge pool on the dispatch
resource channel, never checks phantom custody, and never records mint or
discharge transitions. It also panics for substrate-shape violations. Bridge
ref custody cannot be implemented in Aburo without dodging into wire/AST or
bypassing custody.

## Smallest honest implementing diff

1. Widen generated typed-row adapters in `koru_std/runtime.kz` using the same
   rules ordinary AST dispatch already uses:
   - input integer field <- `.int_val`;
   - input `[]const u8`/string field <- `.string_val` if needed;
   - input single pointer field <- `.string_val` token resolved through
     `koru_interpreter.resolveDispatchResource`;
   - output single pointer/branch pointer field -> opaque pool token through
     `registerDispatchResource`.
   Keep unsupported shapes as typed dispatch errors, never coercions.
2. Add a bridge-owned ordinal adapter part (tentative `bridge.ordinal.kz`)
   and join it from `bridge.kz`. Public tor shape should mirror the existing
   fixed-row membrane discipline, not source text:
   `br`, `capability`, `argcount`, `fieldrows[8]`, `kinds[8]`,
   `plainints[8]`, `refs[8]string`; fixed receipt out, including failure
   class/outcome/delivery evidence. Kind 1 is inline int; kind 2 is bridge
   ref token string in `refs`. Unsupported kind is a machine refusal.
   `[8]string` was compile-probed this session on `/tmp/koru-ms-head`: legal.
3. Resolve the bridge's bound scope at comptime/runtime through the same
   scope table backing `get-scope` (likely factor a small public
   scope-runtime lookup helper rather than duplicating table walking).
   `events_fn` maps dense capability ordinal to event name. Do not use verb
   spellings as invocation input; names are internal metadata only.
4. Before dispatch, install `br.pool` with `setDispatchPool(pool, scope)`,
   validate capability/row shape against `input_fn`, and enforce the same
   borrow/spend custody rules using pool token lookup:
   - spend specs from `discharges_spec_fn`: named arg token must be a live
     handle in this scope carrying exactly the required obligation, not
     tainted;
   - borrow phantoms from `input_fn`: token must be a live handle carrying
     the required state.
   Then call the scope's ordinal dispatcher. Catch typed dispatch/domain
   errors and map them to stable machine failure classes rather than panic.
5. After dispatch, perform the same obligation bookkeeping as
   `recordDispatchObligations`, but directly over the typed row vocabulary:
   creates specs mint/acquire handles for string token fields in
   `DispatchResult`; discharge specs retire the input token after successful
   dispatch. Dependencies derive from input tokens that already name held
   handles. The logic should be factored/neutral if possible; copying the
   exact target-HEAD semantics is preferable to synthesizing AST rows, which
   the membrane lane explicitly forbids as a public substrate workaround.
6. Regression-first probe: one scope with `open -> *Handle<opened!>` (or the
   branch's exact passing phantom spelling), `use(handle: *Handle<opened>)`,
   and `close(handle: *Handle<!opened>)`; drive only the new bridge ordinal
   surface. Prove mint evidence, correct-state use, close/discharge, and a
   wrong-state/dead-token refusal as a machine class with no process panic.
   Include a plain-int control proving the numeric membrane is unchanged.

## Explicit non-goals / portability

Do not re-solve numeric invocation. Canonical Aburo main already carries
numeric evaluator rows to `std/runtime:invoke-ordinal`; plain-int verticals
remain plain-int only. Do not invent serialized ref persistence, transfer,
revocation, expiry, final public failure taxonomy, string payload transport,
or multi-runtime policy. Porting to `recwar/collapse-land` is separate:
that tree has split runtime files and newer `ref_id` provenance, so the same
adapter should eventually bind kind-2 tokens to runtime identity rather than
raw handle strings; membrane-substrate HEAD lacks that machinery.
