#!/usr/bin/env bash
# The Zig run already matched expected.txt. Generate fresh C from the same source.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "${KORU_INPUT:-input.k}" expected.txt "$work/"
cd "$work"
koruc input.k --lang=c
test -s output_emitted.c
test ! -e a.out
if [ -n "${KORU_CC_ORACLE:-}" ]; then
    "$KORU_CC_ORACLE" -O -fstruct-passing output_emitted.c -o program
else
    cc -std=c99 output_emitted.c -o program
fi
./program > actual.txt
diff -u expected.txt actual.txt
