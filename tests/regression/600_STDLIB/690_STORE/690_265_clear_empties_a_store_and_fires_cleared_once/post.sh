#!/bin/bash
# Discarding the count is legal. A terminal in place of the interceptor
# body must get the same diagnostic as the other store lifecycle arms.
set -eu
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
cd "$work"
cat >input.k <<'KORU'
import std/store
std/store:new(rows, capacity: 8) { v: i64 }
! cleared _ |> _
KORU
if "${KORUC:-koruc}" build input.k >log 2>&1; then
    echo 'Expected a diagnostic for the terminal cleared body'
    exit 1
fi
cat log
grep -F 'error[KORU161]' log
grep -F 'the `! cleared` interceptor body must start with an invocation' log
if grep -E 'panic:|SIGABRT' log; then exit 1; fi
