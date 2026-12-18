#!/usr/bin/env bash
set -euo pipefail
report=$(zig test output_emitted.zig 2>&1) || { echo "$report" >&2; exit 1; }
grep -Fq "Imported target in a clone...OK" <<<"$report" || { echo "$report" >&2; exit 1; }
surface=$(koruc input.k glance --app 2>&1)
grep -Fq '|unclaimed → emit-zig' <<<"$surface"
