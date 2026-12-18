#!/usr/bin/env bash
set -euo pipefail
surface=$(koruc input.kz glance --app 2>&1)
grep -Fq '|unclaimed → unresolved' <<<"$surface"
grep -Fq '|zig → emit-zig' <<<"$surface"
grep -Fq '|zig[optimized] → emit-zig' <<<"$surface"
! grep -Fq 'This is not Zig.' output_emitted.zig
