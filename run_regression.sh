#!/bin/bash
# Koru Regression Test Suite
# This CANNOT lie - it actually compiles and runs everything

# NOTE: We do NOT use 'set -e' because we need to capture and handle
# all errors explicitly. set -e can cause the script to exit unexpectedly
# when a test fails, preventing proper error reporting.
#
# However, we DO use 'set -o pipefail' to ensure pipeline failures are caught.
# Without this, 'zig build | tail' would always succeed even if zig build fails.
set -o pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Shared regression helpers
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./scripts/regression_lib.sh
source "$SCRIPT_DIR/scripts/regression_lib.sh"

# Set up environment for module resolution
export KORU_STDLIB="$PWD/koru_std"
export KORU_PATH="$PWD"

# The coherence watchers, in one place because BOTH run paths must reach them.
# They lived inline at the end of the sequential path, past the point parallel
# mode exits — so `--parallel`, which is the documented way to run the suite,
# skipped every one of them. A watcher the normal path cannot reach does not
# block anything, however loudly its comment says "blocking": prose-check's
# check A was failing unnoticed, and its duplicate-test-id check could not have
# caught the 210_166 collision two sessions created.
#
# Appends to FAILED_TESTS, which both paths already consult before exiting.

# A board does not stop at latest.json. korulang_org's status pipeline is
# what turns a run into a PUBLISHED board: aggregate-history folds the new
# snapshot into history.json, and the post-status gate compares the counts
# against what Discord last broadcast and posts on change. When nobody ran
# it the feed froze — measured 2026-09-22: three boards (1820→1832) ran
# while the posted board sat at 1818, and the gate was never the problem;
# the invocation was. This step IS the fix, not a notification about it.
#
# A missing sibling repo or a missing node is a skip — the suite is still
# the suite. A FAILED publish is a loud warning, not a test failure: the
# board stands, but the silence that let it strand is exactly what the
# warning exists to kill. Runs only on a full board (filtered runs write
# no snapshot — there is nothing to publish).
publish_board_to_site() {
    local site_dir="${KORULANG_ORG_DIR:-../korulang_org}"
    [ -f "$site_dir/scripts/aggregate-history.js" ] || return 0
    command -v node >/dev/null 2>&1 || return 0
    echo ""
    echo -e "${BLUE}Publishing board to korulang_org...${NC}"
    # aggregate-history only — Discord announce is the ceremony's LAST step
    # (post-deploy), never mid-run: announcing before the site deploys links
    # readers to stale test pages. post-status-if-changed.js stays available
    # via `pnpm build:status` for the explicit post-deploy call.
    if (cd "$site_dir" && node scripts/aggregate-history.js); then
        echo -e "${GREEN}✅ board publish step done${NC}"
    else
        echo -e "${YELLOW}⚠️  board publish FAILED — the run stands, but korulang_org did not get it${NC}"
    fi
}

# Float one event to sidetrack. Fire-and-forget — the sink is passive, and a
# dead endpoint must never stall or fail a run. Empty KORU_SIDETRACK_URL
# disables floating entirely.
board_float() {
    [ -n "${KORU_SIDETRACK_URL:-}" ] || return 0
    curl -s -m 1 -X POST "$KORU_SIDETRACK_URL" \
        -H 'Content-Type: application/json' -d "$1" >/dev/null 2>&1 || true
}

# Print the ten slowest tests from the run's timing TSV. Runs for filtered
# runs too (which write no snapshot), so a single slow test is visible without
# a full board. Cached rows are ~0ms and sort last naturally.
report_slowest_tests() {
    local file="${KORU_TIMING_FILE:-}"
    [ -s "$file" ] || return 0
    local n tab
    n=$(wc -l < "$file" | tr -d ' ')
    tab=$(printf '\t')
    echo ""
    echo "SLOWEST TESTS (${n} timed):"
    sort -t "$tab" -k4,4nr "$file" | head -10 | while IFS="$tab" read -r path start end dur status cached; do
        [ -n "$path" ] || continue
        printf '  %7sms  %-9s %s\n' "$dur" "$status" "$path"
    done
}

# Float the board delta: diff the just-written test markers against the
# PREVIOUS latest.json — must run before save-snapshot overwrites it. --diff
# existed as an opt-in flag, which meant a regression only surfaced when
# someone thought to ask; measured 2026-09-26: a foreign parser commit
# reddened 210_133 mid-board and nothing floated it past the transcript.
# Full boards only — a filtered run leaves stale markers on unridden tests
# and would fabricate deltas out of them.
board_delta() {
    [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ] || return 0
    command -v node >/dev/null 2>&1 || return 0
    echo ""
    echo -e "${BLUE}Board delta vs previous snapshot:${NC}"
    local delta_out
    delta_out=$(node scripts/diff-snapshots.js 2>&1) || true
    echo "$delta_out"
    BOARD_DELTA_OUT="$delta_out"
    # The ledger records this board's regressed/fixed events — append-only,
    # so "we shed garbage" is visible history, not scrollback. Its human
    # report prints on stderr here; the open set rides the float payload.
    local ledger_json
    ledger_json=$(node scripts/regression-ledger.js record <<< "$delta_out" || echo '{}')
    local payload
    payload=$(KORU_LEDGER_JSON="$ledger_json" node -e '
        const led = JSON.parse(process.env.KORU_LEDGER_JSON || "{}");
        console.log(JSON.stringify({
            _type: "koru.regression.delta",
            head: process.env.KORU_BOARD_HEAD || "unknown",
            regressed: led.regressed || [],
            fixed: led.fixed || [],
            open_regressions: led.open || 0
        }));' 2>/dev/null)
    [ -n "$payload" ] && board_float "$payload"
    return 0
}

# Populated by board_delta — the diff-snapshots transcript, section headers
# included. The FAILED TESTS reports read it to tag each failure, so "which
# of these reds are new?" doesn't require joining two sections by eye.
BOARD_DELTA_OUT=""

# Tag a FAILED_LIST/FAILED_TESTS entry with its delta status: REGRESSED when
# the delta lists it under REGRESSIONS (was green), NEW-TO-BOARD when it
# arrived failing under NEW TESTS, CHANGED for other status flips into
# failure (todo→failure etc.), standing otherwise. `  ❌ NAME` appears under
# both REGRESSIONS and NEW TESTS — only the enclosing section separates
# them, so this walks the headers. Non-test failures (registry-coherence,
# prose-check, …) and filtered runs (delta never computed) tag nothing.
failure_verdict() {
    [ -n "${BOARD_DELTA_OUT:-}" ] || return 0
    local n="${1%%\(*}" section="" l
    case "$n" in [0-9][0-9][0-9]_*) ;; *) return 0 ;; esac
    while IFS= read -r l; do
        case "$l" in
            "⚠️  REGRESSIONS "*)    section=reg ;;
            "🆕 NEW TESTS "*)       section=new ;;
            "📝 OTHER CHANGES "*)   section=chg ;;
            "✅ IMPROVEMENTS "*|"🗑️  REMOVED TESTS "*) section= ;;
            "  ❌ $n"|"  ❌ $n "*)
                [ "$section" = reg ] && { echo " ← REGRESSED"; return 0; }
                [ "$section" = new ] && { echo " ← NEW-TO-BOARD"; return 0; } ;;
            "  📝 $n: "*"→ failure"*)
                [ "$section" = chg ] && { echo " ← CHANGED"; return 0; } ;;
        esac
    done <<< "$BOARD_DELTA_OUT"
    echo " ← standing"
}

run_coherence_watchers() {
    # prose-check's check A reads live test markers, so it has to tell OUR lock
    # from a foreign suite's. Without this it would see the lock we ourselves
    # hold and refuse every time.
    export KORU_SUITE_PID=$$

    # Diagnostic-code drift in src/errors.zig — fires when a code is
    # emitted-but-undeclared, declared-but-never-emitted, or pinned-but-undeclared.
    # Cannot lie: it runs the real scan over real source.
    echo ""
    echo -e "${BLUE}Running registry-coherence watcher...${NC}"
    if ! zig run "$SCRIPT_DIR/scripts/registry_check.zig"; then
        FAILED_TESTS="$FAILED_TESTS registry-coherence"
        echo -e "${RED}❌ registry-coherence watcher fired (diagnostic-code drift)${NC}"
    else
        echo -e "${GREEN}✅ registry coherent${NC}"
    fi

    # No-prose / pipeline coherence (enforcement E). Blocks on A (a generated file
    # was hand-edited), B (prose re-entered the config), C (duplicate NNN_NNN test
    # ids), D (a comptime transform with no module mirror).
    echo ""
    echo -e "${BLUE}Running prose-check (no-prose pipeline coherence)...${NC}"
    if ! bash "$SCRIPT_DIR/scripts/prose_check.sh"; then
        FAILED_TESTS="$FAILED_TESTS prose-check"
        echo -e "${RED}❌ prose-check fired — see the failing check above${NC}"
    fi

    # Wall census: the harness's guard surface must match its register
    # (scripts/WALLS.md). Fires when a guard is added without a row
    # (UNREGISTERED), a row's guard leaves the harness (STALE), or an anchored
    # wall's identifying text is gone (MISSING-ANCHOR). A forgotten wall gets
    # measured against with the wrong predicate, rebuilt, or bypassed — this
    # keeps the inventory derived instead of remembered.
    echo ""
    echo -e "${BLUE}Running wall-check (guard surface vs scripts/WALLS.md)...${NC}"
    if ! bash "$SCRIPT_DIR/scripts/wall_check.sh"; then
        FAILED_TESTS="$FAILED_TESTS wall-check"
        echo -e "${RED}❌ wall-check fired — the guard surface drifted from its register${NC}"
    fi

    # Git wall: the committed tree must not carry paths .gitignore refuses.
    # The oracle is .gitignore via check-ignore --no-index; grandfather rows
    # live in scripts/git_wall_allowlist.txt and shrink as cleanup replays
    # purge them. Pre-commit runs the staged twin (hooks/pre-commit).
    echo ""
    echo -e "${BLUE}Running git-wall (committed tree vs .gitignore)...${NC}"
    if ! bash "$SCRIPT_DIR/scripts/git_wall.sh" --committed; then
        FAILED_TESTS="$FAILED_TESTS git-wall"
        echo -e "${RED}❌ git-wall fired — tracked repo rot or an unregistered allowlist gap${NC}"
    fi

    # Variant coverage: every emittable stdlib helper symbol must appear as
    # bare code in at least one test's output_emitted.zig. A variant no test
    # produces is invisible surface — it ships with zero executions behind it
    # (__kz_wd was found by hand exactly there). Runs here, after a full
    # board, because the artifacts it reads are ephemeral; on a thin artifact
    # set the check voids its own verdict rather than reporting the emitter
    # uncovered.
    echo ""
    echo -e "${BLUE}Running variant-coverage (emitter variants vs emitted artifacts)...${NC}"
    if ! python3 "$SCRIPT_DIR/invariants/checks/check_variant_coverage.py" \
            "$SCRIPT_DIR/koru_std" "$SCRIPT_DIR/tests/regression" \
            "$SCRIPT_DIR/invariants/checks/variant-coverage.allow"; then
        FAILED_TESTS="$FAILED_TESTS variant-coverage"
        echo -e "${RED}❌ variant-coverage fired — emitter surface no test has ever produced (see above)${NC}"
    fi
}

# Initialize counters
TOTAL_TESTS=0
PASSED_TESTS=0
SKIPPED_TESTS=0
TODO_TESTS=0
BROKEN_TESTS=0
BENCHMARK_TESTS=0
LEAKED_TESTS=0
PRIORITY_TESTS=0
FAILED_TESTS=""
PRIORITY_LIST=""

# Memory leak detection flag (default: ON)
# Use --ignore-leaks to disable strict leak checking
CHECK_LEAKS=true

# Unit test execution flag (default: ON for a full board).
# A filtered run asks about a handful of tests, not the whole compiler, so it
# skips the 400+ unit suite unless --run-units is passed explicitly.
# --skip-units always wins; --run-units forces them back on.
RUN_UNIT_TESTS=true
UNIT_TESTS_EXPLICIT=false

# Compiler rebuild flag (default: ON)
# Use --no-rebuild to skip rebuilding the compiler (for rapid iteration)
REBUILD_COMPILER=true

# Verbose error output flag (default: OFF)
# Use --verbose to show full stderr output on failures (not truncated)
VERBOSE=false

# Artifact retention flag (default: OFF)
# Use --keep-artifacts to preserve per-test build artifacts for successful tests
KEEP_ARTIFACTS=false

# Concurrent-suite override (default: OFF)
# A second suite anywhere on this machine is refused by default: two suites
# thrash the same cores/disk and both come out slower than running them serially.
# --allow-concurrent (or KORU_ALLOW_CONCURRENT=1) opts out. This does NOT relax
# the per-checkout lock, which guards artifact corruption, not just perf.
ALLOW_CONCURRENT=${KORU_ALLOW_CONCURRENT:+true}
ALLOW_CONCURRENT=${ALLOW_CONCURRENT:-false}

# Cache mode (default: OFF). When ON, per-test fingerprints are used to skip
# tests whose inputs haven't changed since the last successful run.
# Set via --cache; disabled with --no-cache (default).
# Verify mode runs each test both cached and uncached and asserts identical
# outcomes — used to validate the cache logic itself.
CACHE_MODE=off
VERIFY_CACHE=false

# Cross-target equivalence (JS / C#) is OPT-IN (default: OFF). Zig is the
# board's primary target; a test's LANGUAGES marker records what it CAN run,
# not that every board must pay for a second compile + dotnet build. The
# checks still gate on LANGUAGES, so --cross-targets only enables the tests
# that opted in. KORU_CROSS_TARGETS=on does the same for standalone runs.
CROSS_TARGETS=off
case "${KORU_CROSS_TARGETS:-off}" in
    1|true|on|yes) CROSS_TARGETS=on ;;
esac

# Priority list flag (default: OFF)
# Use --priority to list all priority items
SHOW_PRIORITY=false

# Shared Zig cache for faster builds (reuse compiled modules across tests)
# This dramatically speeds up the test suite by not rebuilding koru modules for each test
ZIG_GLOBAL_CACHE="${TMPDIR:-/tmp}/koru-regression-cache"

# Clean cache flag (default: OFF)
# Use --clean to remove all Zig caches before running tests
CLEAN_CACHE=false

# Parallel execution (default: 8 concurrent jobs).
# Use --parallel N to override (N=1 forces the old sequential mode).
# Result counting reads on-disk SUCCESS/FAILURE markers (source of truth), so the
# verdict is identical to sequential — parallel only changes wall-clock.
PARALLEL_JOBS=8

# Backend-binary cache (default: ON). The built backend compiler binary is
# reused across tests that share a handler set — sound because the program AST
# is now a runtime input (program.ast.json), not baked into the binary. Keyed
# on the backend's build inputs + a compiler-source salt, so any compiler/stdlib
# edit invalidates every cached binary. Measured across the suite: 779 test
# backends collapse to ~121 distinct binaries (top two keys cover 57% of tests).
# Disable with --no-backend-cache when investigating cache-correctness.
BACKEND_CACHE_MODE=on

echo "════════════════════════════════════════"
echo "    KORU REGRESSION TEST SUITE"
echo "════════════════════════════════════════"
echo ""

# Check for help first
if [ "$1" = "--help" ] || [ "$1" = "-h" ]; then
    echo "KORU REGRESSION TEST SUITE - Comprehensive Testing & Debugging"
    echo ""
    echo -e "${CYAN}RUNNING TESTS:${NC}"
    echo "  ./run_regression.sh                    Run all tests (memory leak checks enabled)"
    echo "  ./run_regression.sh 1                  Run tests 100-199"
    echo "  ./run_regression.sh 83                 Run tests 830-839"
    echo "  ./run_regression.sh 501                Run exact test 501"
    echo "  ./run_regression.sh 501 502 503        Run multiple specific tests"
    echo "  ./run_regression.sh smoke              Run curated smoke test suite"
    echo ""
    echo -e "${CYAN}TEST STATUS & INSPECTION:${NC}"
    echo "  ./run_regression.sh --status           Show current test status from disk markers"
    echo "  ./run_regression.sh --list             List all tests with their status"
    echo "  ./run_regression.sh --last-run         Show results from last full run"
    echo "  ./run_regression.sh --js-sweep         Measure every eligible test against the JS"
    echo "                                         target (the JS-regression canary; JS is not"
    echo "                                         expected to be coherent). Add --js-baseline-"
    echo "                                         update to pin the passing set, --fail-on-"
    echo "                                         regression to make a JS drop fail the run."
    echo ""
    echo -e "${CYAN}RESIDUALS:${NC}"
    echo "  ./run_regression.sh --todo-sweep       Drive the residuals instead of the board:"
    echo "                                         run every parked test and every declared"
    echo "                                         witness, report what became true unnoticed."
    echo "                                         Writes no snapshot; never moves the board."
    echo ""
    echo -e "${CYAN}REGRESSION DETECTION & DEBUGGING:${NC}"
    echo "  ./run_regression.sh --diff             Compare current vs last snapshot"
    echo "  ./run_regression.sh --diff OLD NEW     Compare two specific snapshots"
    echo "  ./run_regression.sh --regressions      Show failing tests and when they last passed"
    echo "  ./run_regression.sh --history 123      Show test history across all snapshots"
    echo "  ./run_regression.sh --history 9100/998 Show history with category/number"
    echo ""
    echo -e "${CYAN}OPTIONS:${NC}"
    echo "  --ignore-leaks                         Run without memory leak checks"
    echo "  --no-rebuild                           Skip compiler rebuild (for rapid iteration)"
    echo "  --skip-units                           Skip unit tests (default: run on a full board, skipped on a filtered run)"
    echo "  --run-units                            Run unit tests even on a filtered run"
    echo "  --roundtrip [filter]                   Canonical-printer round-trip sweep (delegates to scripts/roundtrip_harness.sh; no snapshot)"
    echo "  --compcert                             Check C-marked tests with CompCert 3.18 against Zig and expected output"
    echo "  --cross-targets                        Run JS/C# equivalence checks for tests whose LANGUAGES opt in (default: off)"
    echo "  --no-cross-targets                     Skip JS/C# equivalence checks (default)"
    echo "  --verbose                              Show full stderr output on failures (not truncated)"
    echo "  --priority                             List all tests marked as PRIORITY"
    echo "  --clean                                Clean all Zig caches before running (fresh build)"
    echo "  --cache                                Enable per-test result cache (skip unchanged tests)"
    echo "  --no-cache                             Disable result cache (default)"
    echo "  --verify-cache                         Run each test twice (cached + uncached), assert parity"
    echo "  --no-backend-cache                     Disable backend-binary reuse across tests (default: on)"
    echo "  --keep-artifacts                        Keep per-test artifacts even on success (uses lots of disk)"
    echo "  --parallel N                           Run N tests concurrently (default: 8; N=1 = sequential)"
    echo "  --allow-concurrent                     Permit a second suite while one is already running machine-wide"
    echo "                                         (default: refuse — concurrent suites thrash CPU/disk, both slower)"
    echo ""
    echo -e "${CYAN}SNAPSHOT SYSTEM:${NC}"
    echo "  After each full run, a snapshot is saved to test-results/ with:"
    echo "    - Timestamp and git commit hash"
    echo "    - Complete test status (pass/fail/skip/todo/broken)"
    echo "    - Per-test wall time (durationMs) and the slowest-test report"
    echo "    - Automatically tracked for regression detection"
    echo ""
    echo -e "${CYAN}HISTORY TRACKER:${NC}"
    echo "  The --history command shows when a test was last passing and identifies"
    echo "  the exact commit where it broke. Includes git bisect hints for debugging."
    echo ""
    echo -e "${CYAN}EXAMPLES:${NC}"
    echo "  ${GREEN}# Run specific test and check if it regressed${NC}"
    echo "  ./run_regression.sh 501"
    echo "  ./run_regression.sh --history 501"
    echo ""
    echo "  ${GREEN}# Run full suite, then check for regressions${NC}"
    echo "  ./run_regression.sh"
    echo "  ./run_regression.sh --diff"
    echo ""
    echo "  ${GREEN}# Debug a failing test across history${NC}"
    echo "  ./run_regression.sh --history 998"
    echo "  git bisect start"
    echo "  git bisect bad <commit-where-it-broke>"
    echo "  git bisect good <commit-where-it-passed>"
    echo ""
    exit 0
fi

# Check for special commands first (--status, --list, --priority)
if [ "$1" = "--status" ]; then
    # Generate and display status using Node script
    # This reads actual test markers (SUCCESS/FAILURE/TODO/SKIP/BROKEN) from test dirs
    if command -v node >/dev/null 2>&1; then
        node scripts/generate-status.js --format=cli
    else
        echo -e "${RED}❌ Node.js not found. Install Node.js v18+ to use --status${NC}"
        echo ""
        echo "Alternative: Run tests to see current state:"
        echo "  ./run_regression.sh"
        exit 1
    fi
    exit 0
fi

if [ "$1" = "--kz-convertible" ]; then
    # The .kz -> .k migration-backlog lint. Fast preview by default; add
    # --verify to compile-gate candidates in an isolated worktree (read-only).
    exec bash scripts/kz_convertible.sh "${2:-}"
fi

if [ "$1" = "--js-sweep" ]; then
    # JS-target regression canary: measure every eligible (positive, passing)
    # test that does NOT opt into JS via LANGUAGES, against the JS emitter.
    # JS is intentionally not-coherent, so this never fails on incomplete
    # coverage — it only fails (with --fail-on-regression) when a test that
    # previously PASSED on JS stops passing. Writes js-sweep-results.jsonl and
    # diffs against test-results/js-sweep-baseline.json; never flips markers.
    if [ ! -x "./zig-out/bin/koruc" ]; then
        echo -e "${RED}❌ koruc not built. Run 'zig build' first (or the full suite).${NC}"
        exit 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo -e "${RED}❌ python3 not found — the JS sweep needs python3.${NC}"
        exit 1
    fi
    shift
    exec python3 scripts/js-sweep.py "$@"
fi

if [ "$1" = "--std-compiles" ]; then
    # The koru_std rot lint: full-pipeline compile of a probe importing each
    # stdlib module. Catches modules no green test compiles end-to-end.
    exec bash scripts/std_compiles.sh
fi

if [ "$1" = "--priority" ]; then
    # List all tests marked with PRIORITY
    echo -e "${RED}🔥 PRIORITY ITEMS${NC}"
    echo "════════════════════════════════════════"
    echo ""
    FOUND_ANY=false
    while IFS= read -r -d '' priority_file; do
        FOUND_ANY=true
        test_dir=$(dirname "$priority_file")
        test_name=$(basename "$test_dir")
        priority_content=$(cat "$priority_file" 2>/dev/null)
        echo -e "${YELLOW}$test_name${NC}"
        if [ -n "$priority_content" ]; then
            echo "$priority_content" | sed 's/^/  /'
        fi
        echo ""
    done < <(find tests/regression -name "PRIORITY" -type f -print0 | sort -z)

    if [ "$FOUND_ANY" = false ]; then
        echo "No priority items found."
        echo ""
        echo "To mark a test as priority:"
        echo "  echo 'Description of issue' > tests/regression/.../PRIORITY"
    fi
    exit 0
fi

if [ "$1" = "--last-run" ]; then
    # Show results from last full run (snapshot)
    if command -v node >/dev/null 2>&1; then
        if [ -f "test-results/latest.json" ]; then
            # Format and display the snapshot
            node -e "
const fs = require('fs');
const snap = JSON.parse(fs.readFileSync('test-results/latest.json', 'utf-8'));
// Backfill inScope/passRate for older snapshots
const s = snap.summary;
if (s.inScope === undefined) {
    s.inScope = s.total - s.todo - s.skipped - s.broken;
    s.passRate = s.inScope > 0 ? ((s.passed / s.inScope) * 100).toFixed(1) : '0.0';
}
console.log('═══════════════════════════════════════════════════════════');
console.log('LAST FULL RUN RESULTS');
console.log('═══════════════════════════════════════════════════════════');
console.log('');
console.log('Timestamp:', new Date(snap.timestamp).toLocaleString());
console.log('Git commit:', snap.gitCommit);
console.log('Flags:', snap.commandFlags || '(none)');
console.log('');
console.log(\`RESULTS: \${s.passed}/\${s.inScope} in-scope passed (\${s.passRate}%)  [\${s.total} total]\`);
console.log(\`  ✅ \${s.passed} passing\`);
if (s.failed > 0) console.log(\`  ❌ \${s.failed} failed\`);
if (s.untested > 0) console.log(\`  ❔ \${s.untested} untested\`);
if (s.todo > 0) console.log(\`  📝 \${s.todo} TODO       (excluded from %)\`);
if (s.skipped > 0) console.log(\`  ⏭️  \${s.skipped} skipped    (excluded from %)\`);
if (s.broken > 0) console.log(\`  🔧 \${s.broken} broken     (excluded from %)\`);
"
        else
            echo -e "${RED}❌ No snapshot found${NC}"
            echo ""
            echo "Run a full test suite first:"
            echo "  ./run_regression.sh"
        fi
    else
        echo -e "${RED}❌ Node.js not found. Install Node.js v18+ to use --last-run${NC}"
        exit 1
    fi
    exit 0
fi

if [ "$1" = "--diff" ]; then
    # Compare snapshots to detect regressions
    if command -v node >/dev/null 2>&1; then
        if [ $# -eq 1 ]; then
            # Compare current state vs last snapshot
            node scripts/diff-snapshots.js
        elif [ $# -eq 3 ]; then
            # Compare two specific snapshots
            node scripts/diff-snapshots.js "$2" "$3"
        else
            echo "Usage:"
            echo "  ./run_regression.sh --diff              # Compare current vs last run"
            echo "  ./run_regression.sh --diff <old> <new>  # Compare two snapshots"
            exit 1
        fi
    else
        echo -e "${RED}❌ Node.js not found. Install Node.js v18+ to use --diff${NC}"
        exit 1
    fi
    exit 0
fi

if [ "$1" = "--history" ]; then
    # Show history of a specific test across snapshots
    if command -v node >/dev/null 2>&1; then
        if [ $# -eq 2 ]; then
            # Show history for specified test
            node scripts/test-history.js "$2"
        else
            echo "Usage:"
            echo "  ./run_regression.sh --history <test-id>"
            echo ""
            echo "Examples:"
            echo "  ./run_regression.sh --history 123          # Show history for test 123"
            echo "  ./run_regression.sh --history 9100/456     # Test 456 in category 9100"
            echo ""
            echo "Shows when a test was last passing and which commits broke it."
            exit 1
        fi
    else
        echo -e "${RED}❌ Node.js not found. Install Node.js v18+ to use --history${NC}"
        exit 1
    fi
    exit 0
fi

if [ "$1" = "--regressions" ]; then
    # Show currently-failing tests and when they last passed
    if command -v node >/dev/null 2>&1; then
        node scripts/show-regressions.js
    else
        echo -e "${RED}❌ Node.js not found. Install Node.js v18+ to use --regressions${NC}"
        exit 1
    fi
    exit 0
fi

if [ "$1" = "--list" ]; then
    # List all tests with descriptions
    echo "═══════════════════════════════════════════════════════════"
    echo "KORU REGRESSION TESTS"
    echo "═══════════════════════════════════════════════════════════"
    echo ""

    CURRENT_CATEGORY=""
    while IFS= read -r -d '' test_dir; do
        TEST_NAME=$(basename "$test_dir")

        # Only process directories that match test naming pattern (digits optionally followed by letter, then underscore)
        # This matches the Node.js generate-status.js filtering logic and prevents listing subdirectories like test_lib/
        if ! [[ "$TEST_NAME" =~ ^[0-9]+[a-z]?_ ]]; then
            continue
        fi

        # Check if this is a test directory (has input.kz or TODO or SKIP or BROKEN)
        # Note: Tests can have README.md for documentation - that doesn't make them category directories
        if [ ! -f "$test_dir/input.kz" ] && [ ! -f "$test_dir/input.k" ] && [ ! -f "$test_dir/TODO" ] && [ ! -f "$test_dir/SKIP" ] && [ ! -f "$test_dir/BROKEN" ]; then
            # Not a test directory - skip it (might be category/docs directory)
            continue
        fi

        # Print category header
        PARENT_DIR=$(basename "$(dirname "$test_dir")")
        if [ "$PARENT_DIR" != "regression" ] && [ "$PARENT_DIR" != "$CURRENT_CATEGORY" ]; then
            CURRENT_CATEGORY="$PARENT_DIR"
            CATEGORY=$(echo "$PARENT_DIR" | sed 's/^[0-9]*_//' | tr '_' ' ')
            echo ""
            echo -e "${CYAN}$CATEGORY${NC}"
            echo "────────────────────────────────────"
        fi

        # Show test with status
        if [ -f "$test_dir/TODO" ]; then
            DESC=$(head -1 "$test_dir/TODO" 2>/dev/null || echo "")
            echo -e "  ${YELLOW}📝${NC} $TEST_NAME - $DESC"
        elif [ -f "$test_dir/SKIP" ]; then
            REASON=$(head -1 "$test_dir/SKIP" 2>/dev/null || echo "")
            echo -e "  ${GREEN}⏭️ ${NC} $TEST_NAME - $REASON"
        elif [ -f "$test_dir/BROKEN" ]; then
            REASON=$(head -1 "$test_dir/BROKEN" 2>/dev/null || echo "")
            echo -e "  ${RED}🔧${NC} $TEST_NAME - $REASON"
        elif [ -f "$test_dir/SUCCESS" ]; then
            # Try to get description from test or parent SPEC.md
            echo -e "  ${GREEN}✅${NC} $TEST_NAME"
        elif [ -f "$test_dir/FAILURE" ]; then
            FAIL_REASON=$(cat "$test_dir/FAILURE" 2>/dev/null || echo "")
            echo -e "  ${RED}❌${NC} $TEST_NAME ($FAIL_REASON)"
        else
            echo -e "     $TEST_NAME"
        fi
    done < <(find tests/regression -mindepth 1 -type d -not -path '*/_archive/*' -print0 | sort -z)

    echo ""
    exit 0
fi

# The invocation's own flags, captured HERE because the parse loop below shifts
# every argument off — `$*` at snapshot-writing time is empty. That is what the
# snapshot's commandFlags field is for: a board number is only interpretable
# next to how it was produced, and --cache after a compiler change can hand back
# stale passes the number gives no hint of.
INVOCATION_FLAGS="$*"

# Parse command line arguments for test selection and options
TEST_FILTERS=()
SMOKE_MODE=false

# Filter REQUESTS, for the partial-match guard below. One row per thing the
# caller asked for: a numeric shortcut is ONE request even when it expands to
# two patterns (its patterns joined by tab), while each curated profile pattern
# is its own request (each was chosen to match something). A request whose
# every pattern matches nothing is a question that was never asked.
FILTER_REQUESTS=()

# Profiles are data, not switch cases: tests/regression/profiles/<name>.txt
# holds one glob per line (blank lines and #-comments skipped). Every line
# becomes its own FILTER_REQUEST, so a profile line that rots — matches no
# test dir — refuses upfront instead of silently shrinking the board.
load_profile() {
    local name="$1" file="tests/regression/profiles/$1.txt" line
    case "$name" in
        *[!a-zA-Z0-9_-]*)
            echo -e "${RED}❌ Error: invalid profile name '$name'${NC}"
            exit 1 ;;
    esac
    if [ ! -f "$file" ]; then
        echo -e "${RED}❌ Error: no profile '$name' ($file not found)${NC}"
        echo "Available profiles:"
        for f in tests/regression/profiles/*.txt; do
            [ -f "$f" ] && echo "  $(basename "$f" .txt)"
        done
        exit 1
    fi
    local added=0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        line="$(echo "$line" | tr -d '[:space:]')"
        [ -z "$line" ] && continue
        TEST_FILTERS+=("$line")
        FILTER_REQUESTS+=("$line")
        added=$((added + 1))
    done < "$file"
    if [ "$added" -eq 0 ]; then
        echo -e "${RED}❌ Error: profile '$name' has no patterns${NC}"
        exit 1
    fi
    PROFILE_NAME="$name"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ignore-leaks)
            CHECK_LEAKS=false
            shift
            ;;
        --check-leaks)
            CHECK_LEAKS=true
            shift
            ;;
        --no-rebuild)
            REBUILD_COMPILER=false
            shift
            ;;
        --allow-concurrent)
            ALLOW_CONCURRENT=true
            shift
            ;;
        --todo-sweep)
            # Drive the residuals instead of running the board. Two populations,
            # one verb: the tests parked behind a TODO marker (which the suite
            # skips before compiling, so they can never flip green on their own)
            # and the residuals declared in todo/todo.kz against a named witness.
            #
            # This never contributes to the suite's verdict — it runs the sweep
            # and exits with the sweep's own code, writing no snapshot. That
            # separation is load-bearing: a sweep that could move the published
            # board would make the board a function of who last remembered to
            # run one.
            exec "$SCRIPT_DIR/scripts/todo_sweep.sh" "${@:2}"
            ;;
        --roundtrip)
            # Canonical-printer round-trip category: parse → --print → reparse
            # → tree-compare (canon JSON) + print-stability (byte-compare), over
            # every positive regression test. Like --todo-sweep it never
            # contributes to the suite's verdict — it runs the harness and
            # exits with its own code, writing no snapshot. The board measures
            # "does the program compile and run"; this measures "does the
            # program survive being printed and reparsed" — a different axis
            # the per-test path never exercises. This is the substrate the
            # block editor's save path and the language beautifier both stand
            # on (BLOCK_EDITOR.md §10/§13).
            if [ "$REBUILD_COMPILER" = "true" ]; then
                (cd "$SCRIPT_DIR" && zig build ${KORU_OPTIMIZE:+-Doptimize=$KORU_OPTIMIZE}) || exit 1
            fi
            exec "$SCRIPT_DIR/scripts/roundtrip_harness.sh" "${@:2}"
            ;;
        --run-units)
            # Unit tests are the default for a full board; this is the escape
            # hatch for a filtered run (and keeps old invocations meaningful).
            RUN_UNIT_TESTS=true
            UNIT_TESTS_EXPLICIT=true
            shift
            ;;
        --skip-units)
            RUN_UNIT_TESTS=false
            UNIT_TESTS_EXPLICIT=true
            echo "⏭️  Unit tests DISABLED"
            echo ""
            shift
            ;;
        --compcert)
            export KORU_COMPCERT=on
            shift
            ;;
        --cross-targets)
            CROSS_TARGETS=on
            shift
            ;;
        --no-cross-targets)
            CROSS_TARGETS=off
            shift
            ;;
        --verbose|-v)
            VERBOSE=true
            echo "📢 Verbose mode ENABLED - full stderr output on failures"
            shift
            ;;
        --priority)
            SHOW_PRIORITY=true
            echo ""
            shift
            ;;
        --clean)
            CLEAN_CACHE=true
            shift
            ;;
        --cache)
            CACHE_MODE=on
            shift
            ;;
        --no-cache)
            CACHE_MODE=off
            shift
            ;;
        --verify-cache)
            CACHE_MODE=on
            VERIFY_CACHE=true
            shift
            ;;
        --keep-artifacts)
            KEEP_ARTIFACTS=true
            shift
            ;;
        --backend-cache)
            # Default since 2026-07: kept as an accepted no-op for muscle memory.
            BACKEND_CACHE_MODE=on
            shift
            ;;
        --no-backend-cache)
            BACKEND_CACHE_MODE=off
            shift
            ;;
        --parallel)
            shift
            if [ -n "$1" ] && [ "$1" -eq "$1" ] 2>/dev/null; then
                PARALLEL_JOBS="$1"
                shift
            else
                echo "Error: --parallel requires a number"
                exit 1
            fi
            ;;
        smoke)
            SMOKE_MODE=true
            load_profile smoke
            shift
            ;;
        --profile)
            if [[ -n "$2" ]]; then
                load_profile "$2"
                shift 2
            else
                echo -e "${RED}❌ Error: --profile requires an argument${NC}"
                exit 1
            fi
            ;;
        --filter)
            if [[ -n "$2" ]]; then
                TEST_FILTERS+=("*$2*")
                FILTER_REQUESTS+=("*$2*")
                shift 2
            else
                echo -e "${RED}❌ Error: --filter requires an argument${NC}"
                exit 1
            fi
            ;;
        -*)
            # Other flags are handled by early exit sections (like --help, --status)
            # If we get here, it's an unrecognized flag
            echo -e "${RED}❌ Error: Unrecognized option $1${NC}"
            exit 1
            ;;
        *)
            arg="$1"
            # Normalize path if user provided one (strip trailing slash and directories)
            if [[ "$arg" == *"/"* ]]; then
                arg=$(basename "$arg")
            fi

            if [[ "$arg" =~ ^[0-9]+$ ]]; then
                # Numeric shortcut
                if [ ${#arg} -eq 1 ]; then
                    # 1 -> 100-199 and 1000-1999: ONE request, two patterns
                    TEST_FILTERS+=("${arg}[0-9][0-9]_*")
                    TEST_FILTERS+=("${arg}[0-9][0-9][0-9]_*")
                    FILTER_REQUESTS+=("${arg}[0-9][0-9]_*"$'\t'"${arg}[0-9][0-9][0-9]_*")
                elif [ ${#arg} -eq 2 ]; then
                    # 83 -> 830-839
                    TEST_FILTERS+=("${arg}[0-9]_*")
                    FILTER_REQUESTS+=("${arg}[0-9]_*")
                else
                    # 320 -> 320_*
                    TEST_FILTERS+=("${arg}_*")
                    FILTER_REQUESTS+=("${arg}_*")
                fi
            else
                # Arbitrary substring search
                TEST_FILTERS+=("*${arg}*")
                FILTER_REQUESTS+=("*${arg}*")
            fi
            shift
            ;;
    esac
done

# Use the same collector and workers as the other regression modes. Select
# only C cases, including negative cases whose Zig pass returns early.
if [ "${KORU_COMPCERT:-off}" = on ]; then
    compcert_preflight || exit 1
    export KORU_CC_ORACLE="${KORU_CC_ORACLE:-ccomp}"
    echo "Checking C equivalence with $KORU_CC_ORACLE"
    if [ "${#TEST_FILTERS[@]}" -eq 0 ]; then
        while IFS= read -r marker; do
            dir=${marker%/*}
            TEST_FILTERS+=("${dir##*/}")
        done < <(find tests/regression -name LANGUAGES -type f -exec grep -ilw c {} +)
        [ "${#TEST_FILTERS[@]}" -gt 0 ] || { echo "No CompCert cases found" >&2; exit 1; }
    fi
fi

# A filtered run is an iteration tool; the unit suite is a board-level check.
# Apply the default AFTER parsing, so an explicit --run-units or --skip-units
# always wins. Smoke is a filter too: it is a 7-pattern subset, not a board.
if [ "$UNIT_TESTS_EXPLICIT" != true ] && \
   { [ ${#TEST_FILTERS[@]} -gt 0 ] || [ "$SMOKE_MODE" = true ]; }; then
    RUN_UNIT_TESTS=false
fi

# Workers and the serial path both read this from the environment; the
# --cross-targets gate lives in regression_lib.sh so standalone runs share it.
export KORU_CROSS_TARGETS="$CROSS_TARGETS"

# A filter that matches SOME tests must not silently drop the rest. The zero-
# total case is refused at the end of the run (f1a74bd1); this is the same rule
# per request: six names in, two matched, "ALL TESTS PASSED" is an answer to a
# question that was never asked about the other four. Checked upfront so a
# typo'd control set refuses in milliseconds, not after the matched half ran.
# A request passes if ANY of its patterns matches an actual test directory
# (same predicate as the collectors below: name shape + input/marker file).
if [ ${#FILTER_REQUESTS[@]} -gt 0 ]; then
    UNMATCHED_REQUESTS=()
    for req in "${FILTER_REQUESTS[@]}"; do
        req_matched=false
        while IFS= read -r -d '' dir; do
            regression_target_selected "$dir" || continue
            TN=$(basename "$dir")
            [[ "$TN" =~ ^[0-9]+[a-z]?_ ]] || continue
            if [ -f "$dir/input.kz" ] || [ -f "$dir/input.k" ] || [ -f "$dir/TODO" ] \
               || [ -f "$dir/SKIP" ] || [ -f "$dir/BROKEN" ] || [ -f "$dir/BENCHMARK" ]; then
                req_matched=true
                break
            fi
        done < <(
            IFS=$'\t' read -r -a req_pats <<< "$req"
            find_args=(tests/regression -mindepth 1 -type d "(")
            for i in "${!req_pats[@]}"; do
                if [ "$i" -gt 0 ]; then find_args+=("-or"); fi
                find_args+=("-name" "${req_pats[$i]}")
            done
            find_args+=(")" "-print0")
            find "${find_args[@]}" 2>/dev/null
        )
        if [ "$req_matched" = false ]; then
            UNMATCHED_REQUESTS+=("$(echo "$req" | tr '\t' ' ')")
        fi
    done
    if [ ${#UNMATCHED_REQUESTS[@]} -gt 0 ]; then
        echo -e "${RED}❌ Filter(s) matched no tests:${NC}"
        for req in "${UNMATCHED_REQUESTS[@]}"; do
            echo "   $req"
        done
        echo "   Running the rest anyway would silently answer only the names spelled right."
        echo "   Fix the name(s), or drop them from the invocation."
        exit 1
    fi
fi

# One suite run per MACHINE (perf, not correctness): separate worktrees don't
# corrupt each other's artifacts, but two `--parallel N` suites thrash the same
# cores/disk and BOTH finish slower than running them back-to-back. So a second
# suite anywhere on this box is refused by default. This is a soft guard —
# --allow-concurrent / KORU_ALLOW_CONCURRENT=1 opts out (with a warning), unlike
# the per-checkout lock below, which guards actual artifact corruption.
KORU_MACHINE_LOCK="${TMPDIR:-/tmp}/koru-regression.lock"
KORU_MACHINE_LOCK="${KORU_MACHINE_LOCK%/}"   # strip any trailing slash from $TMPDIR
OWNS_MACHINE_LOCK=false
if mkdir "$KORU_MACHINE_LOCK" 2>/dev/null; then
    OWNS_MACHINE_LOCK=true
else
    OTHER_PID=$(cat "$KORU_MACHINE_LOCK/pid" 2>/dev/null || echo "")
    if [ -n "$OTHER_PID" ] && kill -0 "$OTHER_PID" 2>/dev/null; then
        OTHER_DIR=$(cat "$KORU_MACHINE_LOCK/checkout" 2>/dev/null || echo "unknown checkout")
        OTHER_START=$(cat "$KORU_MACHINE_LOCK/started" 2>/dev/null || echo "")
        ELAPSED=""
        if [ -n "$OTHER_START" ]; then
            SECS=$(( $(date +%s) - OTHER_START ))
            ELAPSED=" · started ${SECS}s ago"
        fi
        if [ "$ALLOW_CONCURRENT" = true ]; then
            echo -e "${YELLOW}⚠️  Another suite is running (pid $OTHER_PID · $OTHER_DIR${ELAPSED}).${NC}"
            echo -e "${YELLOW}   --allow-concurrent set — proceeding anyway; expect both runs to be slower.${NC}"
            echo ""
        else
            echo -e "${RED}❌ A regression suite is already running on this machine.${NC}"
            echo "   pid $OTHER_PID · $OTHER_DIR${ELAPSED}"
            echo "   Concurrent suites thrash CPU/disk and both come out slower."
            echo "   Wait for it, or pass --allow-concurrent to override."
            exit 1
        fi
    else
        # Holder is gone — stale lock from a dead/reaped run. Take it over.
        echo "Stale machine lock (pid ${OTHER_PID:-unknown} gone) — taking over."
        rm -rf "$KORU_MACHINE_LOCK"
        mkdir "$KORU_MACHINE_LOCK" 2>/dev/null && OWNS_MACHINE_LOCK=true
    fi
fi
if [ "$OWNS_MACHINE_LOCK" = true ]; then
    echo "$$"          > "$KORU_MACHINE_LOCK/pid"
    echo "$SCRIPT_DIR" > "$KORU_MACHINE_LOCK/checkout"
    date +%s           > "$KORU_MACHINE_LOCK/started"
    # Only remove the machine lock if WE own it — never rm a concurrent run's lock.
    trap 'rm -rf "$KORU_MACHINE_LOCK"' EXIT
fi

# One suite run per CHECKOUT: per-test artifacts (backend.zig, SUCCESS/FAILURE
# markers) live in the test dirs themselves, so two concurrent runs in the same
# checkout silently corrupt each other's results. Separate worktrees are fine —
# each has its own tests/ tree. mkdir is the portable atomic lock (no flock on
# macOS); a stale lock from a dead run is taken over, not fought.
KORU_RUN_LOCK="$SCRIPT_DIR/.regression-run.lock"
if ! mkdir "$KORU_RUN_LOCK" 2>/dev/null; then
    LOCK_PID=$(cat "$KORU_RUN_LOCK/pid" 2>/dev/null || echo "")
    if [ -n "$LOCK_PID" ] && kill -0 "$LOCK_PID" 2>/dev/null; then
        echo -e "${RED}❌ A regression run (pid $LOCK_PID) is already active in this checkout.${NC}"
        echo "   Two runs in one checkout corrupt each other's test artifacts."
        echo "   Wait for it, or run from a separate worktree."
        exit 1
    fi
    echo "Stale suite lock (pid ${LOCK_PID:-unknown} gone) — taking over."
fi
echo $$ > "$KORU_RUN_LOCK/pid"
# Cleanup covers BOTH locks: the per-checkout lock always, the machine lock only
# if we own it (a concurrent --allow-concurrent run must not delete the holder's).
# This replaces the machine-lock-only trap set above, so it must handle both.
trap 'rm -rf "$KORU_RUN_LOCK"; [ "$OWNS_MACHINE_LOCK" = true ] && rm -rf "$KORU_MACHINE_LOCK"; [ -n "${KORUC_SNAPSHOT_DIR:-}" ] && rm -rf "$KORUC_SNAPSHOT_DIR"' EXIT

# Display what we're running
if [ "$SMOKE_MODE" = true ]; then
    echo "🔥 SMOKE TEST MODE - Running curated test suite"
    echo ""
elif [ -n "${PROFILE_NAME:-}" ]; then
    echo -e "${CYAN}Running profile:${NC} $PROFILE_NAME (tests/regression/profiles/$PROFILE_NAME.txt)"
    echo ""
elif [ ${#TEST_FILTERS[@]} -gt 0 ]; then
    # Join patterns with space for display
    DISPLAY_FILTERS=$(echo "${TEST_FILTERS[*]}" | sed 's/\*//g')
    echo -e "${CYAN}Running with filters:${NC} $DISPLAY_FILTERS"
    echo ""
fi

# Sidetrack float — run-level events land here and run_single_test.sh posts
# each red as it falls, so a failure surfaces while the suite is live instead
# of sitting in a transcript until someone greps. Fire-and-forget: a dead sink
# must never move a run. KORU_SIDETRACK_URL= (empty) disables floating.
export KORU_SIDETRACK_URL="${KORU_SIDETRACK_URL-http://localhost:6274/t/koru/events}"
export KORU_BOARD_HEAD="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
export KORU_RUN_SCOPE=board
{ [ "$SMOKE_MODE" = true ] || [ ${#TEST_FILTERS[@]} -gt 0 ]; } && export KORU_RUN_SCOPE=filtered

# ════════════════════════════════════════
# COMPILER BUILD - Ensure tests run against current code
# ════════════════════════════════════════
if [ "$REBUILD_COMPILER" = true ]; then
    # KORU_OPTIMIZE=ReleaseFast builds a fast koruc for the suite — the
    # compiler's own Debug safety checks are not what the board judges
    # (emitted programs still compile -O Debug), and the frontend's
    # stdlib analysis is the dominant per-test cost at ~3x Debug speedup.
    echo "🔨 Building compiler..."
    BUILD_LOG="${TMPDIR:-/tmp}/koru-zig-build.log"
    if [ "$VERBOSE" = true ]; then
        if ! zig build ${KORU_OPTIMIZE:+-Doptimize=$KORU_OPTIMIZE} 2>&1; then
            echo ""
            echo -e "${RED}❌ Compiler build failed${NC}"
            exit 1
        fi
    else
        if zig build ${KORU_OPTIMIZE:+-Doptimize=$KORU_OPTIMIZE} >"$BUILD_LOG" 2>&1; then
            tail -5 "$BUILD_LOG"
        else
            echo ""
            echo -e "${RED}❌ Compiler build failed${NC}"
            echo ""
            echo "Last 80 lines (full log at $BUILD_LOG):"
            echo "────────────────────────────────────────"
            tail -80 "$BUILD_LOG"
            echo "────────────────────────────────────────"
            echo ""
            echo "Tip: re-run with --verbose to stream the full build output"
            exit 1
        fi
    fi
    echo ""
fi

# ════════════════════════════════════════
# COMPILER SNAPSHOT - freeze the binary this run tests against
# ════════════════════════════════════════
# `zig-out/bin/koruc` is a mutable path, and a suite run holds it open for
# minutes. Anything that writes it mid-run — the unit-test step below, a
# concurrent `zig build` in this checkout, an agent rebuilding while the suite
# walks — silently swaps the compiler under a run already in progress, and the
# resulting board is a blend no single compiler ever produced.
#
# So the run tests a COPY, taken once, here. The snapshot is private to this
# run and removed by the same trap that releases the lock.
#
# `cp -p` is load-bearing — the cache salt is an mtime over the compiler
# sources INCLUDING the binary, so a fresh mtime would invalidate every cached
# backend on every run.
#
# THE NAME AND DEPTH ARE LOAD-BEARING TOO. koruc computes its koru_home from
# its own exe path (module_resolver.zig): the parent of bin/, and one level up
# AGAIN only when that parent's basename starts with "zig-out" (the dev
# checkout layout). A snapshot named anything else resolves koru_home to its
# own directory and the emitted backend cannot find src/ast.zig. So the
# snapshot lives at <checkout>/zig-out-run-$$/bin/koruc — the same shape as
# zig-out/bin, sibling of it, private to this run. (The original rescue put it
# in the lock dir, which koru_home cannot resolve; measured: the emitted
# backend referenced <lock>/src/ast.zig and failed the zig cache check.)
if [ ! -x "./zig-out/bin/koruc" ]; then
    echo -e "${RED}❌ No compiler at ./zig-out/bin/koruc — cannot snapshot.${NC}"
    echo "   Build it first, or drop --no-rebuild."
    exit 1
fi
KORUC_SNAPSHOT_DIR="$SCRIPT_DIR/zig-out-run-$$"
mkdir -p "$KORUC_SNAPSHOT_DIR/bin"
KORUC="$KORUC_SNAPSHOT_DIR/bin/koruc"
cp -p "./zig-out/bin/koruc" "$KORUC" || {
    echo -e "${RED}❌ Could not snapshot the compiler to $KORUC${NC}"
    exit 1
}
export KORUC
echo "📌 Compiler snapshot: $KORUC"
echo ""

# ════════════════════════════════════════
# ZIG CACHE MANAGEMENT - Speed up compilation
# ════════════════════════════════════════
if [ "$CLEAN_CACHE" = true ]; then
    echo "🧹 Cleaning Zig caches..."
    rm -rf "$ZIG_GLOBAL_CACHE"
    find tests/regression -name ".zig-cache" -type d -exec rm -rf {} + 2>/dev/null || true
    find tests/regression -name "zig-out" -type d -exec rm -rf {} + 2>/dev/null || true
    echo "   Cleaned global cache and per-test caches"
    echo ""
fi

# Ensure global cache directory exists
mkdir -p "$ZIG_GLOBAL_CACHE"

# Export artifact retention flag for regression_lib.sh
export KEEP_ARTIFACTS

# Export cache config for run_single_test.sh.
export KORU_CACHE_MODE="$CACHE_MODE"
if [ "$CACHE_MODE" = "on" ]; then
    # shellcheck source=scripts/regression_cache.sh
    source "$(dirname "${BASH_SOURCE[0]}")/scripts/regression_cache.sh"
    export KORU_COMPILER_MTIME
    KORU_COMPILER_MTIME=$(cache_compute_compiler_mtime "$(pwd)")
    echo "💾 Result cache ENABLED (compiler snapshot mtime: $KORU_COMPILER_MTIME)"
    if [ "$VERIFY_CACHE" = true ]; then
        echo "🔍 Cache parity verification ENABLED — running each test twice"
        export KORU_VERIFY_CACHE=on
    fi
fi

# Backend-binary cache setup. A test's key is the content of its backend's LINKED
# CLOSURE plus that test's own generated inputs (backend_cache_key, in
# scripts/regression_cache.sh), so a file the backend never links — src/main.zig,
# a koru_std/*.kz module — no longer invalidates anything. Nothing is computed
# here: the first backend staged derives its closure, memoised per build-file
# content so one walk serves the whole suite.
export BACKEND_CACHE_MODE
export BACKEND_CACHE_DIR
if [ "$BACKEND_CACHE_MODE" = "on" ]; then
    # shellcheck source=scripts/regression_cache.sh
    source "$(dirname "${BASH_SOURCE[0]}")/scripts/regression_cache.sh"
    BACKEND_CACHE_DIR="$ZIG_GLOBAL_CACHE/koru-backend-cache"
    mkdir -p "$BACKEND_CACHE_DIR"
    # One closure per run, computed by the first test to stage a backend and
    # reused by every other (validated by comparing the build file byte for byte).
    # Sound because a run FREEZES the compiler sources: editing src/ while a suite
    # is live already makes every test red with errors quoting the edit, which is
    # why the harness forbids it. A standalone run has no such guarantee and
    # carries its own pid in the path, so it recomputes.
    export KORU_BACKEND_CLOSURE="$BACKEND_CACHE_DIR/.inputs.$$"
    echo "🗄  Backend-binary cache ENABLED (keyed on the linked closure, dir: $BACKEND_CACHE_DIR)"
fi
# --clean should also drop per-test cache fingerprints (the Zig cache cleanup
# above leaves them intact otherwise).
if [ "$CLEAN_CACHE" = true ]; then
    find tests/regression -name ".cache-fingerprint" -delete 2>/dev/null || true
fi

if [ "$CHECK_LEAKS" = true ]; then
    echo "🔍 Memory leak checking ENABLED - leaks will fail tests"
else
    echo "⚠️  Memory leak checking DISABLED - leaks will NOT fail tests"
fi

# ── Per-test timing ────────────────────────────────────────────────────────
# One TSV row per test, appended by the workers (run_single_test.sh) or by the
# serial loop. A full board embeds it in the snapshot; every run prints the
# slowest ten, so a filtered run can answer "what cost 40s?" too.
KORU_TIMING_FILE="${TMPDIR:-/tmp}/koru-timings.$$.tsv"
: > "$KORU_TIMING_FILE"
export KORU_TIMING_FILE

if [ "$CROSS_TARGETS" = "on" ]; then
    echo "🎯 Cross-target checks ENABLED (JS/C#; LANGUAGES still decides which tests)"
else
    echo "🎯 JS/C# checks disabled (--cross-targets enables them)"
fi
echo "⏱  Per-test timings: $KORU_TIMING_FILE"
echo ""

# ════════════════════════════════════════
# UNIT TESTS - Run first for fast feedback
# ════════════════════════════════════════
UNIT_TESTS_PASSED=true
UNIT_TEST_OUTPUT=""
if [ "$RUN_UNIT_TESTS" = true ]; then
    echo "════════════════════════════════════════"
    echo "    UNIT TESTS (zig build test --summary all)"
    echo "════════════════════════════════════════"
    echo ""

    UNIT_TEST_LOG="${TMPDIR:-/tmp}/koru-unit-test.log"
    if zig build test --summary all 2>&1 | tee "$UNIT_TEST_LOG"; then
        echo ""
        echo -e "${GREEN}✅ All unit tests passed${NC}"
        echo ""
    else
        echo ""
        echo -e "${RED}❌ Unit tests FAILED${NC}"
        echo ""
        UNIT_TESTS_PASSED=false
    fi
    UNIT_TEST_OUTPUT=$(cat "$UNIT_TEST_LOG")

    # Parse unit test results and save to JSON
    if command -v node >/dev/null 2>&1; then
        node scripts/parse-unit-tests.js "$UNIT_TEST_LOG" 2>/dev/null || true
    fi

    echo "════════════════════════════════════════"
    echo "    REGRESSION TESTS"
    echo "════════════════════════════════════════"
    echo ""
else
    echo "⏭️  Unit tests skipped (filtered run; --run-units to include them)"
    echo ""
fi

board_float "{\"_type\":\"koru.regression.start\",\"head\":\"$KORU_BOARD_HEAD\",\"scope\":\"$KORU_RUN_SCOPE\",\"jobs\":$PARALLEL_JOBS}"

# ════════════════════════════════════════
# PARALLEL MODE - Fast execution with helper script
# ════════════════════════════════════════
if [ "$PARALLEL_JOBS" -gt 1 ]; then
    echo "⚡ Parallel mode: $PARALLEL_JOBS concurrent jobs"
    echo ""

    # Collect test directories
    LIST_FILE=$(mktemp /tmp/koru-parallel-list.XXXXXX)
    FILTERED_LIST=$(mktemp /tmp/koru-parallel-filtered.XXXXXX)
    # This trap REPLACES the lock-releasing one set above, so it must release
    # the locks too — a trap that only cleans temp files leaks both locks on
    # every --parallel run, which is how the suite is normally invoked. The
    # runners reap a dead holder's lock, so the leak self-heals for them; a
    # reader that trusts the lock without testing liveness does not.
    cleanup_parallel_files() {
        rm -f "$LIST_FILE" "$FILTERED_LIST"
        rm -rf "$KORU_RUN_LOCK"
        [ "$OWNS_MACHINE_LOCK" = true ] && rm -rf "$KORU_MACHINE_LOCK"
        # This trap REPLACES the one set after the compiler snapshot, so it
        # must also remove the snapshot. It did not: every --parallel run
        # leaked one zig-out-run-<pid>/ (9.2MB), which is how 1,398 of them
        # and 12GB accumulated. SIGKILL still cannot be caught; a startup
        # sweep is the only cover for that case.
        [ -n "${KORUC_SNAPSHOT_DIR:-}" ] && rm -rf "$KORUC_SNAPSHOT_DIR"
        return 0
    }
    trap cleanup_parallel_files EXIT

    FILTER_PATTERNS=()
    for pattern in "${TEST_FILTERS[@]}"; do
        if [ -n "$pattern" ]; then
            FILTER_PATTERNS+=("$pattern")
        fi
    done

    if [ ${#FILTER_PATTERNS[@]} -eq 0 ]; then
        find tests/regression -mindepth 1 -type d -not -path '*/_archive/*' -print0 | sort -z > "$LIST_FILE"
    else
        find_args=(tests/regression -mindepth 1 -type d "(")
        for i in "${!FILTER_PATTERNS[@]}"; do
            if [ $i -gt 0 ]; then find_args+=("-or"); fi
            find_args+=("-name" "${FILTER_PATTERNS[$i]}")
        done
        find_args+=(")" "-print0")
        find "${find_args[@]}" | sort -z > "$LIST_FILE"
    fi

    # Filter to actual test directories
    : > "$FILTERED_LIST"
    while IFS= read -r -d '' dir; do
        regression_target_selected "$dir" || continue
        TEST_NAME=$(basename "$dir")
        if [[ "$TEST_NAME" =~ ^[0-9]+[a-z]?_ ]]; then
            if [ -f "$dir/input.kz" ] || [ -f "$dir/input.k" ] || [ -f "$dir/TODO" ] || [ -f "$dir/SKIP" ] || [ -f "$dir/BROKEN" ] || [ -f "$dir/BENCHMARK" ]; then
                printf '%s\0' "$dir" >> "$FILTERED_LIST"
            fi
        fi
    done < "$LIST_FILE"

    TOTAL_TESTS=$(
        python3 - "$FILTERED_LIST" <<'PY'
import sys
with open(sys.argv[1], 'rb') as f:
    data = f.read()
print(data.count(b'\0'))
PY
    )
    echo "Running $TOTAL_TESTS tests..."
    echo ""

    # Clean up previous SUCCESS/FAILURE markers for tests we're about to run.
    # Match serial behavior: do not clear markers for TODO/SKIP/BENCHMARK/BROKEN or category-skipped tests.
    # When --cache is on, leave markers in place: cache_check uses the prior
    # SUCCESS marker as evidence of a passing prior run, and regression_run_one_test
    # clears markers internally before re-running anyway.
    if [ "${KORU_CACHE_MODE:-off}" != "on" ]; then
        while IFS= read -r -d '' dir; do
            if [ -f "$dir/BENCHMARK" ] || [ -f "$dir/TODO" ] || [ -f "$dir/SKIP" ] || [ -f "$dir/BROKEN" ]; then
                continue
            fi
            if [ -f "$(dirname "$dir")/SKIP" ]; then
                continue
            fi
            rm -f "$dir/SUCCESS" "$dir/FAILURE" 2>/dev/null
        done < "$FILTERED_LIST"
    fi

    # Cold-start guard: every backend build keys on the same linked closure,
    # so one serial warm-up fills the cache for the whole wave. Without it, N
    # workers each miss and run a full backend compile under contention —
    # measured 2026-11-22: 12 parallel ReleaseFast builds all starved past the
    # per-test 600s timeout and nothing ever stored.
    WARM_DIR=""
    while IFS= read -r -d '' dir; do
        if { [ -f "$dir/input.k" ] || [ -f "$dir/input.kz" ]; } \
           && [ ! -f "$dir/MUST_ERROR" ] && [ ! -f "$dir/TODO" ] \
           && [ ! -f "$dir/SKIP" ] && [ ! -f "$dir/BROKEN" ] \
           && [ ! -f "$dir/BENCHMARK" ]; then
            WARM_DIR="$dir"
            break
        fi
    done < "$FILTERED_LIST"
    if [ -n "$WARM_DIR" ]; then
        echo "🔥 Warming backend cache with $(basename "$WARM_DIR")..."
        env REGRESSION_QUIET=true CHECK_LEAKS="$CHECK_LEAKS" VERBOSE="$VERBOSE" ZIG_GLOBAL_CACHE="$ZIG_GLOBAL_CACHE" \
            KORU_CROSS_TARGETS="$CROSS_TARGETS" KORU_TIMING_FILE="$KORU_TIMING_FILE" \
            ./run_single_test.sh "$WARM_DIR" >/dev/null 2>&1 || true
    fi

    # Run in parallel, capture output for debugging only. Per-run temp path
    # (like LIST_FILE above): a fixed name let two concurrent runs — e.g. in
    # different worktrees — truncate and interleave each other's output.
    PARALLEL_OUTPUT=$(mktemp /tmp/koru-parallel-output.XXXXXX)
    env REGRESSION_QUIET=true CHECK_LEAKS="$CHECK_LEAKS" VERBOSE="$VERBOSE" ZIG_GLOBAL_CACHE="$ZIG_GLOBAL_CACHE" \
        KORU_CROSS_TARGETS="$CROSS_TARGETS" KORU_TIMING_FILE="$KORU_TIMING_FILE" \
        xargs -0 -P "$PARALLEL_JOBS" -I{} ./run_single_test.sh {} < "$FILTERED_LIST" 2>&1 | \
        tee "$PARALLEL_OUTPUT"

    # Count results from on-disk markers (source of truth)
    PASSED_TESTS=0
    FAILED_COUNT=0
    TODO_TESTS=0
    SKIPPED_TESTS=0
    BROKEN_TESTS=0
    BENCHMARK_TESTS=0
    NO_MARKER_COUNT=0
    FAILED_LIST=()
    BROKEN_LIST=()

    while IFS= read -r -d '' dir; do
        TEST_NAME=$(basename "$dir")
        CATEGORY_DIR="$(dirname "$dir")"

        if [ -f "$dir/BENCHMARK" ] || [ -f "$CATEGORY_DIR/BENCHMARK" ]; then
            BENCHMARK_TESTS=$((BENCHMARK_TESTS + 1))
            continue
        fi
        if [ -f "$dir/TODO" ]; then
            TODO_TESTS=$((TODO_TESTS + 1))
            continue
        fi
        # Category-level TODO counts as TODO, not "untested" — match the serial
        # runner and run_single_test.sh. Without this, a category-TODO test has
        # no SUCCESS/FAILURE/TODO marker and falls through to NO_MARKER_COUNT.
        if [ -f "$CATEGORY_DIR/TODO" ]; then
            TODO_TESTS=$((TODO_TESTS + 1))
            continue
        fi
        if [ -f "$CATEGORY_DIR/SKIP" ]; then
            SKIPPED_TESTS=$((SKIPPED_TESTS + 1))
            continue
        fi
        if [ -f "$dir/SKIP" ]; then
            SKIPPED_TESTS=$((SKIPPED_TESTS + 1))
            continue
        fi
        if [ -f "$dir/BROKEN" ]; then
            BROKEN_TESTS=$((BROKEN_TESTS + 1))
            FAIL_REASON=$(head -1 "$dir/FAILURE" 2>/dev/null || echo "broken-test")
            BROKEN_LIST+=("$TEST_NAME(${FAIL_REASON:-broken-test})")
            continue
        fi

        if [ -f "$dir/SUCCESS" ] && [ -f "$dir/FAILURE" ]; then
            FAILED_COUNT=$((FAILED_COUNT + 1))
            FAILED_LIST+=("$TEST_NAME(unknown)")
            continue
        fi
        if [ -f "$dir/SUCCESS" ]; then
            PASSED_TESTS=$((PASSED_TESTS + 1))
            continue
        fi
        if [ -f "$dir/FAILURE" ]; then
            FAILED_COUNT=$((FAILED_COUNT + 1))
            FAIL_REASON=$(head -1 "$dir/FAILURE" 2>/dev/null || echo "failure")
            FAILED_LIST+=("$TEST_NAME(${FAIL_REASON:-failure})")
            continue
        fi

        NO_MARKER_COUNT=$((NO_MARKER_COUNT + 1))
    done < "$FILTERED_LIST"

    echo ""
    echo "════════════════════════════════════════"
    SUMMARY_LINE="RESULTS: $PASSED_TESTS passed, $FAILED_COUNT failed"
    if [ $TODO_TESTS -gt 0 ]; then
        SUMMARY_LINE="$SUMMARY_LINE, $TODO_TESTS TODO"
    fi
    if [ $SKIPPED_TESTS -gt 0 ]; then
        SUMMARY_LINE="$SUMMARY_LINE, $SKIPPED_TESTS skipped"
    fi
    if [ $BROKEN_TESTS -gt 0 ]; then
        SUMMARY_LINE="$SUMMARY_LINE, $BROKEN_TESTS broken"
    fi
    if [ $NO_MARKER_COUNT -gt 0 ]; then
        SUMMARY_LINE="$SUMMARY_LINE, $NO_MARKER_COUNT untested"
    fi
    if [ $BENCHMARK_TESTS -gt 0 ]; then
        if [ $BENCHMARK_TESTS -eq 1 ]; then
            SUMMARY_LINE="$SUMMARY_LINE, 1 benchmark"
        else
            SUMMARY_LINE="$SUMMARY_LINE, $BENCHMARK_TESTS benchmarks"
        fi
    fi
    echo "$SUMMARY_LINE"
    echo "════════════════════════════════════════"

    report_slowest_tests

    if [ "$RUN_UNIT_TESTS" = true ]; then
        if [ "$UNIT_TESTS_PASSED" = true ]; then
            echo -e "${GREEN}✅ Unit tests: PASSED${NC}"
        else
            echo -e "${RED}❌ Unit tests: FAILED${NC}"
        fi
    fi

    # Float the delta BEFORE the snapshot — diff needs the previous
    # latest.json still in place.
    board_delta

    # Save snapshot after full run (not for filtered runs)
    if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
        if command -v node >/dev/null 2>&1; then
            GIT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
            CMD_FLAGS="$INVOCATION_FLAGS"
            echo ""
            node scripts/save-snapshot.js \
                --passed="$PASSED_TESTS" \
                --total="$TOTAL_TESTS" \
                --flags="$CMD_FLAGS" \
                --commit="$GIT_COMMIT" \
                --timings="$KORU_TIMING_FILE" 2>&1 | while read line; do
                echo "  $line"
            done

            # Generate test index for easy lookup
            node scripts/generate-test-index.js 2>&1 | while read line; do
                echo "  $line"
            done
        fi
    fi

    # Show failed tests — each entry tagged by the board delta so a
    # regression, a new-to-board failure, and a standing red read differently.
    if [ "$FAILED_COUNT" -gt 0 ]; then
        echo ""
        echo -e "${RED}FAILED TESTS:${NC}"
        for item in "${FAILED_LIST[@]}"; do
            echo "  $item$(failure_verdict "$item")"
        done
        echo ""
    fi

    if [ "$BROKEN_TESTS" -gt 0 ]; then
        echo ""
        echo -e "${RED}BROKEN TESTS:${NC}"
        for item in "${BROKEN_LIST[@]}"; do
            echo "  $item"
        done
        echo ""
    fi

    # Same full-run gate as the snapshot above: a filtered run asks about a few
    # tests and has no business blocking on corpus-wide coherence.
    if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
        run_coherence_watchers
    fi

    # The board posts even when it is red — the feed reports what was
    # measured, not what was hoped. (Parallel path exits below; the
    # sequential path's twin call sits at the script tail.)
    if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
        publish_board_to_site
    fi

    # A filter that matched nothing is a MISTAKE, not a pass. Zero tests run
    # means the question was never asked, and green is the worst possible answer
    # to a question nobody asked — it is indistinguishable from a real pass.
    if [ ${#TEST_FILTERS[@]} -gt 0 ] && [ "$TOTAL_TESTS" -eq 0 ]; then
        echo -e "${RED}❌ No tests matched:${NC} $DISPLAY_FILTERS"
        echo "   Nothing ran, so nothing passed."
        echo "   Note: in a shell that does not word-split unquoted variables (zsh),"
        echo "   a list in \$VAR arrives as ONE filter. Use \"\${ARR[@]}\" or literal names."
        exit 1
    fi

    # Parallel path exits here and never reaches the script tail — the done
    # float has to live inside this block, and stays AFTER the no-match guard
    # so a start with no done still means "the suite died mid-run." (Parallel
    # counts into FAILED_COUNT; the tail's FAILED_TESTS string stays empty.)
    board_float "{\"_type\":\"koru.regression.done\",\"head\":\"$KORU_BOARD_HEAD\",\"scope\":\"$KORU_RUN_SCOPE\",\"passed\":${PASSED_TESTS:-0},\"failed\":${FAILED_COUNT:-0},\"todo\":${TODO_TESTS:-0},\"skipped\":${SKIPPED_TESTS:-0}}"

    if [ "$FAILED_COUNT" -gt 0 ] || [ "$BROKEN_TESTS" -gt 0 ] || [ "$NO_MARKER_COUNT" -gt 0 ] || [ -n "$FAILED_TESTS" ]; then
        echo -e "${RED}❌ Some tests failed${NC}"
        exit 1
    fi

    if [ "$RUN_UNIT_TESTS" = true ] && [ "$UNIT_TESTS_PASSED" = false ]; then
        echo -e "${YELLOW}⚠️  Regression tests passed, but UNIT TESTS FAILED${NC}"
        exit 1
    fi

    echo -e "${GREEN}✅ ALL TESTS PASSED!${NC}"
    exit 0
fi

# Find all test directories recursively
# Use find to walk both flat and nested structures
# Sort to maintain consistent ordering
CURRENT_CATEGORY=""
while IFS= read -r -d '' test_dir; do
    TEST_NAME=$(basename "$test_dir")

    # Only process directories that match test naming pattern (digits optionally followed by letter, then underscore)
    # This matches the Node.js generate-status.js filtering logic and prevents counting subdirectories like test_lib/
    if ! [[ "$TEST_NAME" =~ ^[0-9]+[a-z]?_ ]]; then
        continue
    fi

    # Check if this is a test directory (has input.kz or TODO or SKIP or BROKEN or BENCHMARK)
    # Note: Tests can have README.md for documentation - that doesn't make them category directories
    if [ ! -f "$test_dir/input.kz" ] && [ ! -f "$test_dir/input.k" ] && [ ! -f "$test_dir/TODO" ] && [ ! -f "$test_dir/SKIP" ] && [ ! -f "$test_dir/BROKEN" ] && [ ! -f "$test_dir/BENCHMARK" ]; then
        # Not a test directory - skip it (might be category/docs directory)
        continue
    fi

    regression_target_selected "$test_dir" || continue
    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    # Cache short-circuit (serial path). Mirrors run_single_test.sh logic.
    SERIAL_CACHE_HIT=false
    if [ "${KORU_CACHE_MODE:-off}" = "on" ]; then
        TEST_CATEGORY_DIR="$(dirname "$test_dir")"
        if [ ! -f "$test_dir/BENCHMARK" ] && [ ! -f "$test_dir/TODO" ] && \
           [ ! -f "$test_dir/SKIP" ] && [ ! -f "$test_dir/BROKEN" ] && \
           [ ! -f "$TEST_CATEGORY_DIR/SKIP" ] && [ ! -f "$TEST_CATEGORY_DIR/BENCHMARK" ] && \
           [ ! -f "$TEST_CATEGORY_DIR/TODO" ]; then
            if cache_check "$test_dir" "$KORU_COMPILER_MTIME"; then
                SERIAL_CACHE_HIT=true
            fi
        fi
    fi

    if [ "$SERIAL_CACHE_HIT" = true ]; then
        # Determine cached outcome from disk markers.
        cached_outcome="unknown"
        [ -f "$test_dir/SUCCESS" ] && [ ! -f "$test_dir/FAILURE" ] && cached_outcome="pass"
        [ -f "$test_dir/FAILURE" ] && cached_outcome="fail"

        if [ "${KORU_VERIFY_CACHE:-off}" = "on" ]; then
            # regression_run_one_test increments counters internally; do not double-count.
            rm -f "$test_dir/SUCCESS" "$test_dir/FAILURE"
            cache_invalidate "$test_dir"
            TIMING_T0=$(koru_now_ms)
            regression_run_one_test "$test_dir" >/dev/null 2>&1
            record_timing_line "$test_dir" "$TIMING_T0" "$(koru_now_ms)" 0
            uncached_outcome="unknown"
            [ -f "$test_dir/SUCCESS" ] && [ ! -f "$test_dir/FAILURE" ] && uncached_outcome="pass"
            [ -f "$test_dir/FAILURE" ] && uncached_outcome="fail"

            if [ "$cached_outcome" = "$uncached_outcome" ]; then
                cache_write "$test_dir" "$KORUC" "$KORU_COMPILER_MTIME"
                echo -e "${GREEN}✓ PARITY${NC}  ${DIM:-}$(basename "$test_dir")${NC} ${DIM:-}(cached+uncached both $cached_outcome)${NC}"
            else
                echo "cache_said=$cached_outcome uncached_said=$uncached_outcome" > "$test_dir/PARITY_VIOLATION"
                echo -e "${RED}🚨 PARITY VIOLATION${NC} $(basename "$test_dir") ${DIM:-}(cache: $cached_outcome, uncached: $uncached_outcome)${NC}"
            fi
        else
            if [ "$cached_outcome" = "pass" ]; then
                echo -e "${GREEN}💾 CACHED${NC} ${GREEN}✓${NC} ${DIM:-}$(basename "$test_dir")${NC}"
                PASSED_TESTS=$((PASSED_TESTS + 1))
            else
                reason=$(head -1 "$test_dir/FAILURE" 2>/dev/null || echo "cached-fail")
                echo -e "${RED}💾 CACHED${NC} ${RED}✗${NC} ${DIM:-}$(basename "$test_dir")${NC} ${DIM:-}($reason)${NC}"
                FAILED_TESTS=$((FAILED_TESTS + 1))
            fi
            CACHED_TESTS=$((${CACHED_TESTS:-0} + 1))
            TIMING_NOW=$(koru_now_ms)
            record_timing_line "$test_dir" "$TIMING_NOW" "$TIMING_NOW" 1
        fi
        continue
    fi

    # NOTE: serial path calls regression_run_one_test directly (NOT the watchdog
    # wrapper) — it increments PASSED_TESTS/FAILED_TESTS in-shell, which a
    # backgrounded subshell would lose. The parallel path (run_single_test.sh,
    # the default for full runs) reads disk markers instead, so it carries the
    # watchdog. Serial is single-test/small-range, where a hang is visible and
    # Ctrl-C-able (not an orphan), and the inner binary timeout still applies.
    TIMING_T0=$(koru_now_ms)
    regression_run_one_test "$test_dir"
    record_timing_line "$test_dir" "$TIMING_T0" "$(koru_now_ms)" 0

    # Update cache after test ran. Cache_write writes on either outcome and
    # refuses if neither SUCCESS nor FAILURE exists (test didn't complete).
    if [ "${KORU_CACHE_MODE:-off}" = "on" ]; then
        cache_write "$test_dir" "$KORUC" "$KORU_COMPILER_MTIME" \
            || cache_invalidate "$test_dir"
    fi
done < <(
    # Sort to maintain consistent ordering
    FILTER_PATTERNS=()
    for pattern in "${TEST_FILTERS[@]}"; do
        if [ -n "$pattern" ]; then
            FILTER_PATTERNS+=("$pattern")
        fi
    done

    if [ ${#FILTER_PATTERNS[@]} -eq 0 ]; then
        # No filter: find all test directories
        find tests/regression -mindepth 1 -type d -not -path '*/_archive/*' -print0 | sort -z
    else
        # With filters: build find command with multiple -name patterns joined by -or
        # Using an array for arguments is safer than building a string for eval
        find_args=(tests/regression -mindepth 1 -type d "(")
        for i in "${!FILTER_PATTERNS[@]}"; do
            if [ $i -gt 0 ]; then
                find_args+=("-or")
            fi
            find_args+=("-name" "${FILTER_PATTERNS[$i]}")
        done
        find_args+=(")" "-print0")
        
        find "${find_args[@]}" | sort -z
    fi
)

# Summary
echo ""
echo "════════════════════════════════════════"

# Build status line with all counters
STATUS_LINE="RESULTS: $PASSED_TESTS/$TOTAL_TESTS passed"

# Add TODO/SKIP/BROKEN counts if any exist
MARKERS=""
if [ $TODO_TESTS -gt 0 ]; then
    MARKERS="$TODO_TESTS TODO"
fi
if [ $SKIPPED_TESTS -gt 0 ]; then
    if [ -n "$MARKERS" ]; then
        MARKERS="$MARKERS, $SKIPPED_TESTS skipped"
    else
        MARKERS="$SKIPPED_TESTS skipped"
    fi
fi
if [ $BROKEN_TESTS -gt 0 ]; then
    if [ -n "$MARKERS" ]; then
        MARKERS="$MARKERS, $BROKEN_TESTS broken"
    else
        MARKERS="$BROKEN_TESTS broken"
    fi
fi

if [ -n "$MARKERS" ]; then
    STATUS_LINE="$STATUS_LINE ($MARKERS)"
fi

if [ $BENCHMARK_TESTS -gt 0 ]; then
    if [ $BENCHMARK_TESTS -eq 1 ]; then
        STATUS_LINE="$STATUS_LINE (1 benchmark)"
    else
        STATUS_LINE="$STATUS_LINE ($BENCHMARK_TESTS benchmarks)"
    fi
fi

if [ $LEAKED_TESTS -gt 0 ]; then
    if [ "$CHECK_LEAKS" = true ]; then
        STATUS_LINE="$STATUS_LINE ($LEAKED_TESTS with memory leaks)"
    else
        STATUS_LINE="$STATUS_LINE ($LEAKED_TESTS with memory leaks [not failing])"
    fi
fi

echo "$STATUS_LINE"
echo "════════════════════════════════════════"

report_slowest_tests

# Report unit test status
if [ "$RUN_UNIT_TESTS" = true ]; then
    if [ "$UNIT_TESTS_PASSED" = true ]; then
        echo -e "${GREEN}✅ Unit tests: PASSED${NC}"
    else
        echo -e "${RED}❌ Unit tests: FAILED${NC}"
    fi
fi

# Float the delta BEFORE the snapshot — diff needs the previous latest.json
# still in place — and before the failure report, which tags entries from it.
# (Sequential path; parallel calls it above.)
board_delta

# Report failed tests — each entry tagged by the board delta (parallel path
# prints its own block in collect_results).
if [ -n "$FAILED_TESTS" ]; then
    echo -e "${RED}❌ FAILED TESTS:${NC}"
    for item in $FAILED_TESTS; do
        echo "  $item$(failure_verdict "$item")"
    done
fi

# Report priority tests
if [ "$PRIORITY_TESTS" -gt 0 ]; then
    echo -e "${RED}🔥 PRIORITY ($PRIORITY_TESTS):$PRIORITY_LIST${NC}"
    echo "   Run './run_regression.sh --priority' for details"
fi

# Save snapshot after full run (not for filtered runs)
# Only save if Node.js is available and this was a full run

if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
    if command -v node >/dev/null 2>&1; then
        # Get git commit hash
        GIT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")

        # Capture command flags
        CMD_FLAGS="$INVOCATION_FLAGS"

        # Save snapshot
        echo ""
        node scripts/save-snapshot.js \
            --passed="$PASSED_TESTS" \
            --total="$TOTAL_TESTS" \
            --flags="$CMD_FLAGS" \
            --commit="$GIT_COMMIT" \
            --timings="$KORU_TIMING_FILE" 2>&1 | while read line; do
            echo "  $line"
        done

        # Generate test index for easy lookup
        node scripts/generate-test-index.js 2>&1 | while read line; do
            echo "  $line"
        done
    fi
fi

# Gated the same way as the parallel path, and as the snapshot: a filtered run
# answers a question about a few tests. Ungated, prose-check's regeneration step
# also left the tree dirty after every single-test invocation.
if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
    run_coherence_watchers
fi
# A filter that matched nothing is a MISTAKE, not a pass. Zero tests run
# means the question was never asked, and green is the worst possible answer
# to a question nobody asked — it is indistinguishable from a real pass.
if [ ${#TEST_FILTERS[@]} -gt 0 ] && [ "$TOTAL_TESTS" -eq 0 ]; then
    echo -e "${RED}❌ No tests matched:${NC} $DISPLAY_FILTERS"
    echo "   Nothing ran, so nothing passed."
    echo "   Note: in a shell that does not word-split unquoted variables (zsh),"
    echo "   a list in \$VAR arrives as ONE filter. Use \"\${ARR[@]}\" or literal names."
    exit 1
fi


# Publish the board to korulang_org — same full-run gate as the snapshot:
# a filtered run wrote no snapshot, so there is nothing to publish.
if [ ${#TEST_FILTERS[@]} -eq 0 ] && [ "$SMOKE_MODE" = false ]; then
    publish_board_to_site
fi

FAILED_N=$(echo $FAILED_TESTS | wc -w | tr -d ' ')
board_float "{\"_type\":\"koru.regression.done\",\"head\":\"$KORU_BOARD_HEAD\",\"scope\":\"$KORU_RUN_SCOPE\",\"passed\":${PASSED_TESTS:-0},\"failed\":${FAILED_N:-0},\"todo\":${TODO_TESTS:-0},\"skipped\":${SKIPPED_TESTS:-0}}"

# Exit with appropriate code
# Success = all regression tests passed AND (unit tests passed OR skipped)
if [ -z "$FAILED_TESTS" ]; then
    if [ "$RUN_UNIT_TESTS" = true ] && [ "$UNIT_TESTS_PASSED" = false ]; then
        echo -e "${YELLOW}⚠️  Regression tests passed, but UNIT TESTS FAILED${NC}"
        exit 1
    else
        echo -e "${GREEN}✅ ALL TESTS PASSED!${NC}"
        exit 0
    fi
else
    echo -e "${RED}❌ Some tests failed${NC}"
    exit 1
fi
