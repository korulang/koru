// PINS: an `if` whose arms are the SAME call differing only in arg
// values, with an IDENTICAL continuation subtree, merges into `if`-
// selects feeding ONE call — `tmp = if (c) then-val else else-val` —
// instead of a branchy pair of call sites (the collatz 3n+1 parity
// step; B19 attribution: branchy tbnz vs clang's tst+csinc).
//
// The pin is SEMANTIC and covers both signs:
//   step — matching arms (`dbl` calls, shared `: v -> v + 7`): the
//          merge must still compute each arm's own answer.
//   split — same call shape but DIFFERENT continuations (`v+100` vs
//           `v+200`): must stay branched — merging would feed the else
//           arm the then produce.
//   tail — same `dbl` head on both arms but the else arm carries an
//          EXTRA continuation step: subtree equality refuses, each arm
//          keeps its own spine.
//   cross — different callees (`dbl` vs `other`): refuses outright.
import std/io

pub tor dbl { n: i64 } -> i64
dbl -> n * 2

pub tor other { n: i64 } -> i64
other -> n + 1000

pub tor step { n: i64 } -> i64

step = if(@rem(n, 2) == 0)
| then |> dbl(n: @divTrunc(n, 2)): v -> v + 7
| else |> dbl(n: 3 * n + 1): v -> v + 7

pub tor split { n: i64 } -> i64

split = if(@rem(n, 2) == 0)
| then |> dbl(n: @divTrunc(n, 2)): v -> v + 100
| else |> dbl(n: 3 * n + 1): v -> v + 200

pub tor tail { n: i64 } -> i64

tail = if(@rem(n, 2) == 0)
| then |> dbl(n: @divTrunc(n, 2)): v -> v + 7
| else
    |> dbl(n: 3 * n + 1): v
    |> other(n: v): w -> w

pub tor cross { n: i64 } -> i64

cross = if(@rem(n, 2) == 0)
| then |> dbl(n): v -> v
| else |> other(n): v -> v

step(n: 4): s1
|> step(n: 5): s2
|> split(n: 4): s3
|> split(n: 5): s4
|> tail(n: 4): s5
|> tail(n: 5): s6
|> cross(n: 4): s7
|> cross(n: 5): s8
|> std/io:print.ln("{{ s1:d }} {{ s2:d }} {{ s3:d }} {{ s4:d }} {{ s5:d }} {{ s6:d }} {{ s7:d }} {{ s8:d }}")
