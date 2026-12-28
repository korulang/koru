#!/usr/bin/env bash
# The former 64-entry cache included argv[0]. Exercise both sides of
# that boundary and the Language Index's selector plus 160 inputs.
set -eu
args=("first argument")
for n in 63 64 161 1281; do
    while (( ${#args[@]} < n )); do args+=("value-${#args[@]}"); done
    actual=$(./output "${args[@]}")
    expected=$(printf 'count: %d\nargv1: first argument\nrest: %d' "$((n + 1))" "$n")
    if [[ "$actual" != "$expected" ]]; then
        printf 'Unexpected output for %d arguments:\n%s\n' "$n" "$actual" >&2
        exit 1
    fi
done
