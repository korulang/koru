#!/bin/bash
# Opt-in integration test. Each import set needs its own metacircular backend.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../../.." && pwd)
export KORU_STDLIB="$repo/koru_std"
compiler=${KORUC:-"$repo/zig-out/bin/koruc"}
work=${1:-$(mktemp -d)}
echo "Artifacts in $work"
cd "$work"
printf '{"paths":{"std":"%s","app":"{{ ENTRY }}"}}\n' "$KORU_STDLIB" >koru.json
# The score recognizer accepts byte addition and multiplication, but no
# subtraction. This fixture folds one exact constant in a bare return.
sed 's/x \* 5/x * (8 - 3)/' "$here/input.k" >body
cat >fold.kz <<'KORU'
~[comptime]
~import std/compiler
~import std/optimize
~std/optimize(fold-weight) { category: kernels }
~pub tor fold-weight { ctx: std/compiler:CompilerContext } -> std/compiler:CompilerContext
~proc fold-weight|zig {
    const std = @import("std");
    for (@constCast(ctx.ast.items)) |*item| {
        if (item.* != .flow or item.flow.impl_of == null) continue;
        var c = &item.flow.body;
        while (c.continuations.len == 1) c = @constCast(&c.continuations[0]);
        if (c.node == null or c.node.? != .branch_constructor) continue;
        const b = &c.node.?.branch_constructor;
        if (!b.is_bare_return) continue;
        if (!std.mem.eql(u8, b.plain_value orelse continue, "@as(i64, @intCast(text.len)) + x * (8 - 3) + y * 2")) continue;
        b.plain_value = "@as(i64, @intCast(text.len)) + x * 5 + y * 2";
        std.debug.print("folded weight\n", .{});
    }
    return ctx;
}
KORU
cat >audit.kz <<'KORU'
~[comptime]
~import std/compiler
~import std/optimize
~std/optimize(observe) { category: audit, run-after: loops }
~pub tor observe { ctx: std/compiler:CompilerContext } -> std/compiler:CompilerContext
~proc observe|zig {
    @import("std").debug.print("audit invoked\n", .{});
    return ctx;
}
KORU
build() {
    local id=$1
    shift
    { for module in "$@"; do echo "import app/$module"; done; cat body; } >input.k
    "$compiler" input.k -o backend.zig >"$id.compile" 2>&1 || { cat "$id.compile"; exit 1; }
    zig build -j4 >"$id.build" 2>&1 || { head -c 1500 "$id.build"; exit 1; }
}
run() {
    local id=$1
    KORU_OPTIMIZER_TRACE=1 KORU_KEY_PLAN=keys-first ./zig-out/bin/backend output >"$id.log" 2>&1
}
check() {
    local id=$1
    build "$@"
    run "$id" || { cat "$id.log"; exit 1; }
    test "$(./output)" = 190
    cp output_emitted.zig "$id.zig"
    grep -E '^optimizer |^key-plan |^audit invoked|^folded weight' "$id.log" | tee "$id.trace"
    "$compiler" input.k explain optimizer json >"$id.explain" 2>&1 || { cat "$id.explain"; exit 1; }
    python3 - "$id" <<'PY'
import json, pathlib, sys
case = sys.argv[1]
def lines(suffix):
    return pathlib.Path(case + suffix).read_text().splitlines()
report, = [json.loads(s)["std/optimizer"] for s in lines(".explain") if s.startswith('{"std/optimizer":')]
passes = [v for k, v in report.items() if k.startswith("Pass ")]
trace = lines(".trace")
assert [p["pass"] for p in passes] == [s.split()[1] for s in trace if s.startswith("optimizer ")]
for step in passes:
    deps = [v for k, v in step.items() if k.startswith("requires.")]
    assert deps == [p["pass"] for p in passes if p["category"] == step.get("run-after")]
choice = report["Key decision 1"]
row = int(choice["site"].split(":")[-2])
assert "! each i |> pick" in pathlib.Path("input.k").read_text().splitlines()[row - 1]
assert choice["keys.eligible"] is True
assert choice["scores.eligible"] == (case != "removed")
assert choice["selected"] == ("keys" if case == "removed" else "scores")
assert any("selected=" + choice["selected"] + " reason=" + choice["reason"] in s for s in trace)
assert lines(".explain").count("audit invoked") == 1
assert lines(".explain").count("folded weight") == int(case != "removed")
PY
}
check forward audit fold
check reverse fold audit
cmp forward.trace reverse.trace
cmp forward.zig reverse.zig
grep -q 'selected=scores' forward.trace
grep -q '__koru_lookup:' forward.zig
grep -q '^folded weight' forward.trace
grep -q '^audit invoked' forward.trace
check removed audit
if grep -Eq 'app.fold|folded weight' removed.trace; then exit 1; fi
grep -q 'selected=keys' removed.trace
grep -q '__koru_mod_lanes' removed.zig
if grep -q '__koru_lookup:' removed.zig; then exit 1; fi
sed 's/category: kernels/category: kernels, run-after: audit/' fold.kz >modified
mv modified fold.kz
build cycle audit fold
if run cycle; then exit 1; fi
grep -q 'dependency cycle' cycle.log
grep -q 'app.fold:fold-weight' cycle.log
grep -q 'app.audit:observe' cycle.log
if grep -q '^optimizer ' cycle.log; then exit 1; fi
cat cycle.log
