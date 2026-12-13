# Video brief — the variant seam (announcement, not documentary)

**Status:** commission-ready. Tool-agnostic — any maker can pick this up.
**Companion to:** `korulang_org/src/routes/blog/variant-seam/+page.svx` (draft post — the video announces, the post argues).

## The announcement

> Koru compiles one contract into four programming languages — Zig, MLIR, Lean 4, and LLVM IR — and links them all into a single binary. The entire user interface is a pipe and a word.

That is the whole claim. Everything else in this document exists to keep the video honest about it.

## What this is not

- **Not a history lesson.** No "we started with MLIR, then tried Lean, then added LLVM." The mechanism was always general; the video shows the mechanism, not the journey.
- **Not "we added LLVM."** LLVM is the receipt, not the story. The story is that the language swallows any representation without the user summoning a toolchain.
- **Not the fframes house style.** Every existing video shares one grammar and it reads "okay," not good — that sameness is the reason this is a commission and not another `src/scenes/*.rs`. Do not reproduce the serif-narrated chapter-mark look, the kit/viz conventions, or the deck-film dialects unless the maker deliberately chooses to.
- **Not a tutorial.** Nobody needs to learn variants from a 60-second video; they need to see that it happens.

## The demo — the spine of the video

One file, four implementations of one contract, one `koruc` invocation, one binary, four agreeing answers. Real terminal capture preferred over recreation — the receipts are the show.

**Source** (verbatim from `tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8225_four_toolchains_one_binary/input.kz`; `~` host markers stripped for display — bodies are contract-derived interiors only, no hand-written signatures):

```koru
import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|mlir {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}

proc compute|lean {
    value * 2
}

proc compute|llvm {
    %r = mul i32 %value, 2
    ret i32 %r
}

compute(value: 21): z |> compute|mlir(value: 21): m |> compute|lean(value: 21): l |> compute|llvm(value: 21): w |> std/io:print.ln("zig={{z:d}} mlir={{m:d}} lean={{l:d}} llvm={{w:d}}")
```

Note what is *not* in this file anymore: no `func.func` header, no `@[export]` attribute, no `define` line, no symbol names, no type signatures restated by hand. The toolchain generates each target's wrapper from the `pub tor` contract — the bodies are pure implementation text. That is the cleaner claim: the pipe and the word are the *entire* interface.

**The run** (verbatim from a real `koruc` build; intermediate plumbing lines elided):

```
✓ Synthesized 3 variant-object link(s) for output binary
✓ Compiled to a.out (Debug)
```

**The answer:**

```
$ ./a.out
zig=42 mlir=42 lean=42 llvm=42
```

To reproduce: `cd ~/src/koru && ./zig-out/bin/koruc <file>.kz` then run the emitted `a.out` in the same directory. Toolchains required on the machine: zig, clang, mlir-opt/mlir-translate, lean — all present on Lars's machine today.

## Suggested shape (~30–60s, maker owns final cut)

1. **The file.** Four bodies in four languages sitting in one contract — the "wait, that's four languages in one file?" beat. Let the viewer read the foreign text before any explanation.
2. **The run.** `koruc` fires; the `3 variant-object link(s)` line is the tell — three foreign toolchains summoned by one word each.
3. **The answer.** `./a.out` prints four columns that agree. No commentary needed; agreement is the argument.
4. **The claim card.** The announcement sentence, or the maker's own phrasing of it. Out.

## Facts the video must not get wrong

- The user **writes the foreign bodies by hand** — correct LLVM IR instructions, a Lean term, MLIR ops. The toolchain swallows the *lowering* AND the ABI wrapper (toolchain invocation, object linking, symbol naming, the `define`/`func.func`/`@[export] def` scaffolding — all generated from the contract), not the *implementation*. Never imply Koru generates the foreign code's logic; it does generate its signature.
- Nothing is "foreign" or "native" in the status sense — all four are equal variants of one contract; zig is merely the default. Avoid "foreign implementations" phrasing; "variant" or naming the toolchain directly is accurate.
- Do **not** claim a differential-testing harness exists. What is shown is four implementations agreeing in one run — that is the receipt; sweeps and auto-diffing are future work (named in the post's open rungs).
- Numbers if numbers appear: **4** implementations, **3** variant-object links, **1** contract, **1** binary.

## Optional material — do not force

These exist and are true, but they belong to the post's argument, not the announcement. Include only if the maker's concept has a natural slot:

- `koruc <file> english` — renders the program's contracts as a markdown spec document; with zero variant bodies it *is* the spec. The todo-system beat.
- The `|english` lifecycle (`spec only` → `implemented; delete the |english body`) — discuss, encode, float, gap-close, delete.
- The unmarked-call-site default (the last residue of the old "native" frame).

## Done means

- A `.mp4` (~30–60s, 1080p) delivered to Lars.
- Uploaded to Bunny CDN as `koru/<name>.mp4` and embedded via `VideoEmbed` in the variant-seam post — **at publish time only**; the post is still `draft: true` and the publish flip is Lars's call.
- House media rules apply: video ships via Bunny (`pub-htnl.b-cdn.net/koru/`), never the site bundle.

## Reference material

- Post draft (the argument this video compresses): `korulang_org/src/routes/blog/variant-seam/+page.svx`
- Predecessor posts on the mlir/lean legs: `foreign-variants` in the same blog
- The pin: `tests/regression/300_ADVANCED_FEATURES/370_VARIANTS/8225_four_toolchains_one_binary/` — `input.kz`, `expected.txt`, `MUST_RUN`
- Prior videos for contrast (the look to *not* match): `fframes-hello/src/*.rs`, `std-store-film/`
- If a HyperFrames/HTML-based production is wanted instead of fframes: the `general-video` and `deck-film` skills exist — but the brief deliberately leaves the toolchain choice to the maker.
