#!/bin/bash
# The partial-match path must discharge __koru_pres.node before delivering
# parse-error; the call signature (site allocator + pres.node) is distinct
# from every in-grammar temp free.
set -u
if [ ! -f output_emitted.zig ]; then
  echo "FAIL: output_emitted.zig missing"
  exit 1
fi
if ! grep -Fq '__koru_pres.node)' output_emitted.zig; then
  echo "FAIL: no partial-match tree discharge emitted"
  exit 1
fi
echo "PASS: partial-match tree freed before parse-error"
