#!/bin/bash
# The tracked-allocator parse must emit the tree-free walker and the
# call-site discharge; both are generated-code evidence the source cannot
# show directly.
set -u
if [ ! -f output_emitted.zig ]; then
  echo "FAIL: output_emitted.zig missing"
  exit 1
fi
if ! grep -Fq '__koru_ptree_free_' output_emitted.zig; then
  echo "FAIL: no __koru_ptree_free_ walker emitted"
  exit 1
fi
if ! grep -Fq '__koru_p_alloc = koru_allocator()' output_emitted.zig; then
  echo "FAIL: parse site did not bind the tracked allocator"
  exit 1
fi
if ! grep -Fq 'std/parser:free' input.k; then
  echo "FAIL: input.k missing std/parser:free call"
  exit 1
fi
echo "PASS: allocator: koru threaded and tree freed"
