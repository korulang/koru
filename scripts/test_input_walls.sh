#!/usr/bin/env bash
# test_input_walls.sh — two guards over tests/regression inputs.
#
#   G-parse  a positive test input must not die at PARSE* under `koruc -c`.
#            Exempt: any dir carrying a behavioral marker — MUST_ERROR,
#            EXPECT, TODO, SKIP, BROKEN, PARSER_TEST — plus category-level
#            TODO/SKIP on the parent. Negative tests legitimately pin parse
#            refusals; parked tests may pin syntax that does not exist yet.
#            Everything else must parse: a PARSE refusal there is an
#            authoring bug, and it silently masks whatever the test exists
#            to claim — ae824c92e pinned two "compiler gaps" whose inputs
#            died at PARSE005 punning; the claimed shapes compiled and ran
#            fine.
#
#   G-pin    an input header declaring "aspirational" must not be a bare
#            input-only dir. Convention (8216/8217, 680_010): park with
#            TODO, or pin the current diagnostic with MUST_ERROR + EXPECT
#            + expected_error.txt, or land it green. A bare dir runs every
#            board and fails forever — a regression, not a pin. (Headers
#            go stale: 400_185 still says "aspirational" and is green, so
#            the check keys on the ABSENCE of any behavioral marker, not
#            on the word alone.)
#
# Test discovery mirrors the harness: dirs under tests/regression (never
# */_archive/*) whose basename matches ^[0-9]+[a-z]?_ and which hold an
# input.k/input.kz. .kjs/.kcs inputs belong to other targets' compilers.
#
# Modes:
#   --staged   check only input files staged in the index (pre-commit twin)
#   --all      check every test input (the watcher invocation; parallel)
#   (default)  same as --all
#
# Run from anywhere: bash scripts/test_input_walls.sh [--staged|--all]
set -o pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
fail=0

KORUC="$ROOT/zig-out/bin/koruc"
[ -x "$KORUC" ] || KORUC="koruc"
export KORUC

# Behavioral markers — a dir carrying any of these is not a bare positive
# test. (PARSER_TEST pins ast.err; EXPECT covers the expected_error.txt
# spelling of negative pins.)
MARKERS="MUST_ERROR EXPECT TODO SKIP BROKEN PARSER_TEST MUST_RUN BENCHMARK NEEDS_RULING PRIORITY EXPECT_TIMEOUT EXPECT_TRAP post.sh"

dir_has_marker() {  # $1 = test dir; checks dir and its category parent
    local d="$1" m
    for m in $MARKERS; do
        [ -f "$d/$m" ] && return 0
    done
    for m in TODO SKIP; do
        [ -f "$(dirname "$d")/$m" ] && return 0
    done
    return 1
}
export -f dir_has_marker
export MARKERS

dir_exempt_parse() {  # negative/parked spellings may die at PARSE*
    local d="$1" m
    for m in MUST_ERROR EXPECT TODO SKIP BROKEN PARSER_TEST; do
        [ -f "$d/$m" ] && return 0
    done
    for m in TODO SKIP; do
        [ -f "$(dirname "$d")/$m" ] && return 0
    done
    return 1
}
export -f dir_exempt_parse

is_test_input() {  # $1 = path; harness-shaped test dir + koruc-owned input
    local f="$1" d b
    d="$(dirname "$f")"; b="$(basename "$d")"
    [[ "$b" =~ ^[0-9]+[a-z]?_ ]] || return 1
    case "$d" in */_archive/*) return 1;; esac
    return 0
}
export -f is_test_input

MODE="${1:---all}"

if [ "$MODE" = "--staged" ]; then
    mapfile -t FILES < <(git diff --cached --name-only --diff-filter=ACM \
        | grep -E '^tests/regression/.*/input\.kz?$' | while read -r f; do
            is_test_input "$f" && printf '%s\n' "$f"
        done || true)
else
    mapfile -t FILES < <(find tests/regression -type f \( -name 'input.k' -o -name 'input.kz' \) \
        -not -path '*/_archive/*' | while read -r f; do
            is_test_input "$f" && printf '%s\n' "$f"
        done | sort)
fi

echo "test-input-walls — parse refusals + aspirational-pin parking (${#FILES[@]} inputs, mode ${MODE})"

# --- G-parse -----------------------------------------------------------------
WORK="$(mktemp "${TMPDIR:-/tmp}/koru-inputwalls.XXXXXX")"
trap 'rm -f "$WORK"' EXIT
for f in "${FILES[@]}"; do
    [ -f "$f" ] || continue
    dir_exempt_parse "$(dirname "$f")" || printf '%s\n' "$f" >> "$WORK"
done

PARSE_VIOL="$(xargs -P 8 -I{} bash -c '
    out="$("$KORUC" -c "$1" 2>&1 || true)"
    if printf "%s" "$out" | grep -qE "error\[PARSE"; then
        printf "      %s\n" "$1"
        printf "%s\n" "$out" | grep -E "error\[PARSE" | head -2 | sed "s/^/        /"
    fi
' _ {} < "$WORK")"

if [ -n "$PARSE_VIOL" ]; then
    echo -e "  ${RED}✗ G-parse${NC} — positive test input(s) die at PARSE under \`koruc -c\`:"
    printf '%s\n' "$PARSE_VIOL"
    echo "      A positive test that cannot parse is an authoring bug; in a pin it"
    echo "      also means the claimed gap was never exercised. Exempt: dirs with"
    echo "      MUST_ERROR/EXPECT/TODO/SKIP/BROKEN/PARSER_TEST or category TODO/SKIP."
    fail=1
else
    echo -e "  ${GREEN}✓${NC} G-parse: every positive input parses"
fi

# --- G-pin -------------------------------------------------------------------
PIN_VIOL="$(printf '%s\n' "${FILES[@]}" | while IFS= read -r f; do
    [ -f "$f" ] || continue
    grep -qi 'aspirational' "$f" 2>/dev/null || continue
    dir_has_marker "$(dirname "$f")" && continue
    printf '      %s — header declares aspirational but the dir has no behavioral marker\n' "$f"
done)"

if [ -n "$PIN_VIOL" ]; then
    echo -e "  ${RED}✗ G-pin${NC} — aspirational pin(s) with no behavioral marker:"
    printf '%s\n' "$PIN_VIOL"
    echo "      Convention (8216/8217, 680_010): park with TODO, or pin the current"
    echo "      diagnostic with MUST_ERROR + EXPECT + expected_error.txt, or land"
    echo "      it green. A bare input-only dir runs every board and fails"
    echo "      forever — a regression, not a pin."
    fail=1
else
    echo -e "  ${GREEN}✓${NC} G-pin: every aspirational header sits on a marked test"
fi

echo ""
if [ "$fail" -ne 0 ]; then
    echo -e "${RED}test-input-walls FAILED${NC}"
    exit 1
fi
echo -e "${GREEN}test-input-walls OK${NC}"
