#!/bin/bash
# 018 — answer to medz/dartc's bench/README.md table.
#
# Ports dartc's four small bench programs to Koru (program.dart is the
# verbatim Dart source from dartc@4b318e2e, MIT) and measures all three
# compilers on this machine with dartc's own protocol: stdout oracle-
# checked against the Dart SDK binary, 6 timed runs per compiler with
# the order rotated each round, peak RSS from a separate
# `/usr/bin/time -l` run, medians reported.
#
# Prerequisites:
#   - koruc on PATH (or KORUC=/path/to/koruc)
#   - dartc binary:  DARTC=/path/to/dartc   (github.com/medz/dartc releases)
#   - Dart SDK:      DART=/path/to/dart     (dart-sdk archive)
#
# Usage: ./run.sh
set -euo pipefail
cd "$(dirname "$0")"

KORUC="${KORUC:-koruc}"
: "${DARTC:?set DARTC=/path/to/dartc}"
: "${DART:?set DART=/path/to/dart}"

for p in sum sieve trees record_sum; do
  mkdir -p "build/$p"
  (cd "build/$p" && "$KORUC" -O ReleaseFast "../../$p/input.k" > koruc.log 2>&1) \
    || { echo "koruc failed for $p"; tail -15 "build/$p/koruc.log"; exit 1; }
  "$DARTC" "$p/program.dart" -o "build/$p/dartc" 2>/dev/null
  "$DART" compile exe "$p/program.dart" -o "build/$p/sdk" 2>/dev/null
done

python3 measure.py
