#!/bin/bash
# Both new values use the old x and y. Stage the shorter floating-point
# calculation first, but commit both only after evaluating both expressions.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat >input.k <<'KORU'
import std/io

pub tor step { x: f64, y: f64, left: i64 } -> f64
step = if(left > 0)
| then |> step(x: x * y + x + y, y: x - y, left: left - 1): r -> r
| else -> x + y

pub tor pair { x: f64, y: f64 } -> f64
pair = step(x, y, left: 2): v |> step(x: v, y, left: 0): r -> r

pub tor middle { x: f64, y: f64 } -> f64
middle = pair(x, y): v |> step(x: v, y, left: 0): r -> r

pub tor outer { x: f64, y: f64 } -> f64
outer = step(x, y: 0.0, left: 0): v |> middle(x: v, y): r -> r

step(x: 3.0, y: 2.0, left: 2): value |> std/io:print.ln("{{ value:d:.1 }}")
outer(x: 3.0, y: 2.0): result |> std/io:print.ln("{{ result:d:.1 }}")
KORU
"${KORUC:-koruc}" build input.k
test "$(./a.out)" = "33.0
37.0"
grep -E 'const __koru_reentry_[01] =' output_emitted.zig |
    sed 's/^[[:space:]]*//' | diff -u - /dev/fd/3 3<<'STAGE'
const __koru_reentry_1 = x - y;
const __koru_reentry_0 = x * y + x + y;
STAGE

# Only two levels of scalar forwarding expand. The recursive step stays callable.
for name in pair middle outer step; do
    signature=$(awk -v event="${name}_event" '
        $1 == "pub" && $2 == "const" && $3 == event { found = 1 }
        found && /fn __koru_handler_impl\(/ { print $1; exit }
    ' output_emitted.zig)
    case "$name" in
        pair|middle) test "$signature" = inline ;;
        outer|step) test "$signature" = fn ;;
    esac
done
