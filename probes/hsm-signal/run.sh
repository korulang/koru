#!/bin/sh
# Run the two experimental modules together, without installing either.
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "${SIGNAL_KZ:-$HOME/armored-rail/signal-lab/koru_std/signal.kz}" "$work/signal.kz"
cp ../../tests/regression/400_RUNTIME_FEATURES/492_HSM/492_001_parallel_phase/hsm.kz input.kz "$work/"
cd "$work"
"${KORUC:-koruc}" input.kz
./a.out >trace 2>&1 || { cat trace; exit 1; }
grep -E '^(alarm|decision|result) ' trace >actual
cat actual
diff -u /dev/stdin actual <<'END'
alarm raw stop-first 0101100
decision rollback 1
result rollback 1
alarm raw release-first 0101100
decision rollback 1
result rollback 1
alarm smooth stop-first 0000110
decision rollback 4
result rollback 4
alarm smooth release-first 0000110
decision promote 4
result promote 4
alarm smooth delayed-stop-first 0000110
decision promote 4
result promote 4
END
