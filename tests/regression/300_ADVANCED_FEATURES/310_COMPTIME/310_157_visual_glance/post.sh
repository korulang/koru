#!/bin/bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp input.k "$work"
cd "$work"
koruc input.k glance --app >glance.log 2>&1 || { cat glance.log; exit 1; }
cat glance.log
grep -F '📡 (main)' glance.log
grep -F '#35E29F' glance.log
grep -F './radio.svg' glance.log
grep -F '📨 my-tor(payload: i64)' glance.log
grep -F '! ❓ ask' glance.log
grep -F '      | halved' glance.log
grep -F '      | ⏱ timeout' glance.log
grep -F '    | 📬 done' glance.log
grep -F '📡 echo(n: i64) -> i64' glance.log
test ! -e backend.zig
test ! -e program.ast.json
# Same name in two modules must not share metadata.
cat > other.k <<'K'
import std/visual
std/visual(echo) { "glyph": "🔊" }
pub tor echo { n: i64 } -> i64
echo -> n
K
{ echo 'import app/other'; cat input.k; } > pair.k
koruc pair.k glance --app >pair.log 2>&1
grep -F '📡 echo(' pair.log
grep -F '🔊 echo(' pair.log
if grep -q 'std.visual' pair.log; then exit 1; fi
sed 's/ask.timeout/ask.late/' input.k > stale.k
if koruc stale.k glance --app >stale.log 2>&1; then exit 1; fi
grep -F 'ask.late' stale.log
# A local manifest supplies defaults only to an opted-in scope.
printf '%s\n' '{"glyph":"🌱","palette":{"accent":"#112233"},"avatar":{"mark":"./seed.svg"}}' >visual-identity.json
sed 's/std\/visual:module .*/std\/visual:module { "accent": "#abcdef" }/' input.k > inherited.k
koruc inherited.k glance --app > inherited.log 2>&1
grep -F '🌱 (main)' inherited.log | grep -F '#abcdef' | grep -F './seed.svg'
grep -F '🌱 echo(' inherited.log
grep -F '📨 my-tor(' inherited.log
printf '%s\n' 'pub tor echo { n: i64 } -> i64' 'echo -> n' > plain.k
koruc plain.k glance --app >plain.log 2>&1
grep -F '  echo(n: i64) -> i64' plain.log
if grep -q '🌱' plain.log; then exit 1; fi
printf '%s\n' 'import std/visual' 'std/visual(missing) { "glyph": "?" }' > unknown.k
if koruc unknown.k glance --app >unknown.log 2>&1; then exit 1; fi
grep -F "unknown tor 'missing'" unknown.log
