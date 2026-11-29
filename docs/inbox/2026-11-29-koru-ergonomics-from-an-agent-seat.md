# Koru from an agent seat — ergonomics notes from a two-hour build

- **Date**: 2026-11-29
- **Tree**: `1b3e0650b` (main)
- **Seat**: an LLM agent working in a sibling repo (`oshun`), no prior Koru
  experience, given a task and a shell.
- **Method**: wrote two new packages — `koru-libs/xml` (XML subset reader,
  Zig-in-`.kz`) and `koru-libs/svg` (SVG scene mapper onto `libs/canvas`) —
  plus four probes and one gallery entry. Everything below is from that
  session; each diagnostic quoted is one I actually hit.

## Short version

The language is easy. The **Zig boundary** is where the time went. Roughly
80% of my failed compiles were valid Koru that fell over in the emitted
`output_emitted.zig`, where the error names a generated symbol and a line
in a file I never wrote.

Iteration is cheap (front end ~0.4 s, full build-and-run ~7 s), so being
wrong often is survivable. That is what makes the language feel effortless
from the outside — not that I knew what I was doing.

## What made it cheap

- **The corpus is the reference.** I learned the grammar by reading
  `canvas/tests/path_probe.k`, `gallery.k`, and `components/flow.kz`. Every
  idiom I needed — tors with named params, `!` arms, `: name` bindings,
  `for` with `! each` — appeared as working code. I never read a language
  spec and never needed to.
- **The `~proc …|zig` hatch.** There was never a wall. A `d`-attribute
  parser and an XML reader are both awkward in a language without runtime
  string equality; both were 20 minutes of Zig inside the module.
- **Obligations, when they engage, are excellent.** The leak fix was:
  change `-> string` to `-> string<std/io:allocated!>`, relax the consumer's
  param to `string<*>`, add `std/io:free(content: …)`. The compiler said
  exactly which names were wrong (`Phantom state mismatch: expected
  'std.io:allocated' but got 'svg_scene:allocated!'`) and the leak checker
  went quiet. That is better than any reference-counting story I know.
- **Fast, precise front-end errors.** `KORU021`, `KORU030`, `KORU161`,
  `PARSE003/005/006` all named the construct and the fix. When the error was
  Koru-level, I fixed it in one edit every time.

## What cost (ranked by time lost)

1. **Emitted-Zig diagnostics are unmapped.** Nine of my compile failures
   were Zig errors in generated code:

   ```
   local constant 'h' shadows local constant from outer scope
   'f' not accessible from inner function
   comptime_int depends on runtime control flow
   error set is discarded
   expected type '…newNode__struct_19558', found '…pushTag__struct_19537'
   ```

   `comptime_int` was my `const eo = if (…) 1 else 0;`. Shadowing was a
   parameter named `f` colliding with an outer binding I could not see. Each
   time I had to open `output_emitted.zig` and read generated code to find
   *my* line. This is the single biggest tax and it is a **mapping problem**,
   not a language problem.

2. **Emission reachability is invisible.** A translation unit only carries
   the canvas event structs that *Koru* code references, so a Zig proc calling
   `koru_libs.koru_canvas.path_move_event.handler(…)` fails with

   ```
   struct '…koru_canvas' has no member named 'path_move_event'
   ```

   until the caller "warms" each verb from Koru. My module now requires
   `koru/svg:warm(f)` before `render`, which is a wart I had to document
   rather than design away.

3. **Conventions are discoverable only by failing.** Each of these cost at
   least one compile:

   | convention | how I learned it |
   |---|---|
   | `~` is `.kz`-only ("the host->Koru switch") | `PARSE003` |
   | bindings from a chain do not reach into nested arms → use `std/store` | two failed probes |
   | module namespaces: `libs/canvas` → `koru_libs.koru_canvas`, but `koru/xml` → `koru_koru.koru_xml` | grepping emitted output |
   | a produce must be bound (`: _`) or the pipeline refuses it | "an unnamed produce cannot be referenced" |
   | qualification names are namespaced: `std/io:allocated!`, not bare `allocated!` | `KORU030` |
   | inserting a statement mid-pipeline silently rebinds the next `\| cl h` arm | `KORU161` |

4. **Punning diagnostics point at the wrong line.** `redundant explicit label
   'doc:'` reported the *next* pipeline step's line in two separate cases,
   which sent me looking in the wrong place.

5. **No runtime string equality.** Documented in `dom/index.kz`, and it is
   the reason the XML reader is Zig rather than Koru. For a language that
   wants parsers written in it, this is the load-bearing gap.

## Fixes, highest value first

1. **Map emitted-Zig errors back to Koru spans.** Even a heuristic — "this
   Zig line came from `svg_scene.k:312`" — would remove most of the time I
   spent. Everything else on this list is smaller.
2. **Make cross-module handler references legal, or emit them
   unconditionally.** The `warm` pattern is a smell that every module author
   will rediscover.
3. **A one-page conventions note** covering the table above — `~`, arm
   scoping, module namespace derivation, produce binding, qualification
   namespacing. The corpus demonstrates the idioms but not these edges.
4. **String equality at runtime**, or a blessed `std/string:eql` tor that a
   `when` guard accepts. Parsers live or die on this.
5. **Point pun/redundant-label errors at the offending argument.**

## Honest disclosure

I write Koru by pattern-matching and letting the compiler correct me; I could
not have written `flow.kz` cold. My code is probably unidiomatic in places:
the `d`-parser is duplicated between probe and module, the `warm` tor exists
only to satisfy emission, and several workarounds (store-mediated handles,
copying values across arm boundaries) are things a fluent author would
restructure. Treat this note as a map of where a newcomer bleeds, not as a
claim about the language's ceiling — the ceiling looked high from here.
