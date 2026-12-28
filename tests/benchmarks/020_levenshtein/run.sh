#!/usr/bin/env sh
# Levenshtein all-pairs — bddicken/languages protocol. Builds input.kz
# once, runs a.out N times with <run_ms> <warmup_ms> <words>, and prints
# each run's CSV line. The correctness oracle is the distance sum:
# 554324 over levenshtein-words.txt.
#
# Usage: ./run.sh [runs] [mode] [run_ms] [warmup_ms]
#        default 3 ReleaseFast 10000 2000
# Env: KORUC, KORU_STDLIB default to the repo. On glibc-2.31 hosts export
# KORU_BACKEND_TARGET=x86_64-linux-gnu.2.31 first.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO="$ROOT/../../.."
KORUC="${KORUC:-$REPO/zig-out/bin/koruc}"
export KORU_STDLIB="${KORU_STDLIB:-$REPO/koru_std}"
RUNS="${1:-3}"
MODE="${2:-ReleaseFast}"
RUN_MS="${3:-10000}"
WARM_MS="${4:-2000}"
SRC="${SRC:-input.kz}"
WORDS="${WORDS:-$ROOT/levenshtein-words.txt}"

[ -x "$KORUC" ] || { echo "koruc not built at $KORUC" >&2; exit 1; }
[ -f "$WORDS" ] || { echo "missing $WORDS — fetch levenshtein-words.txt from bddicken/languages" >&2; exit 1; }
# The driver divides ms by 1000 for benchmarking:run's seconds — sub-
# second budgets mean zero passes and a nan CSV line.
[ "$RUN_MS" -ge 1000 ] && [ "$WARM_MS" -ge 1000 ] || { echo "run.sh: budgets must be >= 1000 ms" >&2; exit 1; }

cd "$ROOT"
"$KORUC" "-O$MODE" "$SRC" > koruc.log 2>&1 || {
    echo "koruc failed"; tail -20 koruc.log; exit 1; }
[ -x ./a.out ] || { echo "no a.out produced"; exit 1; }

i=1
while [ "$i" -le "$RUNS" ]; do
    echo "== run $i =="
    ./a.out "$RUN_MS" "$WARM_MS" "$WORDS"
    i=$((i + 1))
done
