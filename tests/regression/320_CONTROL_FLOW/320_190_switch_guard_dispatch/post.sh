#!/usr/bin/env bash
# The old cond spelling from the Language Index should lead to the
# switch guards exercised by input.k. An unrelated missing tor must not.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > old.k <<'KORU'
import std/io
tor pick { k: i64 } -> i64
pick = cond(k)
| c x when x == 1 -> 2
| c _ -> 0
pick(k: 1): r |> std/io:print.ln("{{ r:d }}")
KORU
if koruc --deep-check old.k > log 2>&1; then exit 1; fi
grep -F "error[KORU040]: unknown tor 'old:cond'" log
grep -F 'switch()' log
grep -F '| [k == 1]' log
grep -F '| default' log

echo 'cond(x: 1)' > other.k
if koruc --deep-check other.k > log 2>&1; then exit 1; fi
grep -F "error[KORU040]: unknown tor 'other:cond'" log
if grep -F 'switch()' log; then exit 1; fi
