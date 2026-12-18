#!/usr/bin/env bash
set -euo pipefail
active=$(koruc input.k --build=fast glance --app 2>&1)
grep -Fq 'build selects input:ping → |zig[alt]' <<<"$active"
other=$(koruc input.k --build=slow glance --app 2>&1)
if grep -Fq 'build selects' <<<"$other"; then echo "$other"; exit 1; fi
test ! -s .zig-cache/koru-links
deps=$(koruc input.k deps --build=fast 2>&1)
if grep -Fq never-install-this <<<"$deps"; then echo "$deps"; exit 1; fi
