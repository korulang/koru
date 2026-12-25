#!/bin/bash
# The discharge must be scope-exit (defer), not an eager step call: the
# produce reads v.kids after the free step and must see live memory.
set -u
if [ ! -f output_emitted.zig ]; then
  echo "FAIL: output_emitted.zig missing"
  exit 1
fi
if ! grep -Fq 'defer __koru_ptree_free_' output_emitted.zig; then
  echo "FAIL: free emitted as eager call, not defer"
  exit 1
fi
if ! grep -Fq '__koru_p_alloc = koru_allocator()' output_emitted.zig; then
  echo "FAIL: parse site did not bind the tracked allocator"
  exit 1
fi
echo "PASS: free deferred past produce reads"
