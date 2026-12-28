#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
result=$(timeout 240 ./output 2>&1) || { echo "$result" >&2; exit 1; }
echo "$result"
[[ "$result" == "verified 3 test body verdicts" ]]
