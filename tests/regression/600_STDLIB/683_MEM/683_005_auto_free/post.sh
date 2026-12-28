#!/usr/bin/env bash
set -eu
test "$(grep -c 'koru_mem.free_event.handler(' output_emitted.zig)" = 1
