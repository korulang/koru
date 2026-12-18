"""Compare Lean's finite-flow checker with Koru before and inside ~test."""
from itertools import product
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests/regression/300_ADVANCED_FEATURES/395_TESTING/395_015_test_auto_discharge/input.kz"
MODEL = ROOT / "examples/differential/obligation_flow.lean"
COMPILER = Path(os.environ.get("KORUC", ROOT / "zig-out/bin/koruc")).resolve()
TOOLCHAIN = "+leanprover/lean4:v4.25.0"

GUARD = """
open Obligation
example (f : Flow) (s : Live) :
    check false s (insert s f) = check true s f := insertionExact f s
example (f : Flow) (s : Live) (bits : List Bool) :
    run (insert s f) bits = run f bits ++ ((run f bits).foldl update s).map Act.spend :=
  preserves f s bits
example (f : Flow) (h : check true [] f = true) (bits : List Bool) :
    Safe [] (run (insert [] f) bits) ∧
    ∀ id, (run (insert [] f) bits).count (.spend id) =
          (run (insert [] f) bits).count (.issue id) := everyExit f h bits
example (f : Flow) (s : Live) :
    check true s f = true ↔ ∀ bits, Safe s (run (insert s f) bits) := acceptance f s
example (handler : Flow) (h : check true [] handler = true)
    (outer : Live) (tail : List Act) (rest : Safe outer tail)
    (fresh : ∀ bits i, i ∈ outer → Act.issue i ∉ run handler bits)
    (deliveries : List (List Bool)) :
    Safe outer ((deliveries.flatMap (run (insert [] handler))) ++ tail) :=
  resumptions handler h outer tail rest fresh deliveries
#print axioms Obligation.resumptions
#print axioms Obligation.acceptance
#print axioms Obligation.insertionExact
#print axioms Obligation.preserves
#print axioms Obligation.everyExit
"""


def oracle(work):
    source = work / "model.lean"
    source.write_text(MODEL.read_text() + GUARD)
    report = subprocess.check_output(["lean", TOOLCHAIN, "--run", source], text=True)
    rows = report.splitlines()
    for theorem in ("resumptions", "acceptance", "insertionExact", "preserves", "everyExit"):
        line = rows.pop(0)
        print(line, flush=True)
        prefix = f"'Obligation.{theorem}' depends on axioms: ["
        if not line.startswith(prefix) or not line.endswith("]") or not set(
                line[len(prefix):-1].split(", ")) <= {"propext", "Classical.choice", "Quot.sound"}:
            raise ValueError(f"unexpected proof dependencies for {theorem}")
    ordered = [tuple(map(int, rows.pop(0).split())) for _ in range(2)]
    if ordered != [(5, 7), (7, 5)]:
        raise ValueError(f"unexpected Lean release order {ordered}")
    check_order(work, ordered)
    cases = list(product(("false", "true"), range(3), range(3)))
    for (auto, left, right), row in zip(cases, rows, strict=True):
        *case, verdict = row.split()
        if case != [auto, str(left), str(right)] or verdict not in ("true", "false"):
            raise ValueError(f"unexpected Lean row {row}")
        yield auto == "true", left, right, verdict == "true"


def declarations():
    declarations, marker, _ = FIXTURE.read_text().partition("~pub tor probeExplicit")
    if not marker:
        raise ValueError("missing acquire/release declarations")
    declarations += """
~pub tor choose { take: bool }
| left
| right
~[pure] proc choose|zig {
    if (take) return .left;
    return .right;
}
"""
    return declarations


def check_order(work, ordered):
    # Make each released payload observable in the real proc. A count
    # alone cannot distinguish spending the wrong handle twice.
    source = declarations()
    start = source.index("~proc release|zig")
    end = source.index("~pub tor choose")
    source = source[:start] + """
~proc release|zig { std.debug.print("release {d}\\n", .{n}); }
~pub tor boundary {}
~proc boundary|zig { std.debug.print("next\\n", .{}); }
""" + source[end:] + """
~acquire(n: 5): a |> acquire(n: 7): b |> choose(take: true)
| left |> release(n: a)
| right |> _
~boundary()
~acquire(n: 5): c |> acquire(n: 7): d |> choose(take: false)
| left |> release(n: c)
| right |> _
"""
    (work / "input.kz").write_text(source)
    subprocess.run([COMPILER, "--deep-check", "input.kz"], cwd=work,
                   check=True, timeout=300, stdout=subprocess.PIPE)
    trace = subprocess.check_output(["zig", "run", "output_emitted.zig"], cwd=work,
                                    text=True, stderr=subprocess.STDOUT, timeout=300)
    want = [f"release {n}" for n in ordered[0]] + ["next"] + [f"release {n}" for n in ordered[1]]
    if trace.splitlines() != want:
        raise ValueError(f"expected {want}, got {trace}")
    print("paired releases", ordered, flush=True)

    # Force the opposite of each real choice. Losing a substitution swaps
    # the expected traces even though both paths still release twice.
    source = declarations() + r"""
fn identity(n: usize) usize { return n; }
fn observe(n: usize) void { std.debug.print("release {d}\n", .{n}); }
"""
    arms = ("left", "right")
    for arm, take in zip(arms, ("false", "true")):
        source += f"""
~test(order {arm}) {{
    ~acquire -> main_module.identity(n)
    ~release -> main_module.observe(n)
    ~choose => {arm}
    ~acquire(n: 5): a |> acquire(n: 7): b |> choose(take: {take})
    | left |> release(n: a)
    | right |> _
}}
"""
    (work / "input.kz").write_text(source)
    emitted = work / "output_emitted.zig"
    emitted.unlink(missing_ok=True)
    subprocess.run([COMPILER, "--deep-check", "input.kz"], cwd=work,
                   check=True, timeout=300, stdout=subprocess.PIPE)
    trace = subprocess.check_output(["zig", "test", emitted.name], cwd=work,
                                    text=True, stderr=subprocess.STDOUT, timeout=300)
    for arm, order in zip(arms, ordered, strict=True):
        expected = f"test.order {arm}..." + "".join(f"release {n}\n" for n in order) + "OK\n"
        if trace.count(expected) != 1:
            raise ValueError(f"expected {expected!r}, got {trace!r}")
    print("mocked paired releases", ordered, flush=True)


def program(left, right, testing, accepted):
    source = declarations()

    def arm(n):
        return " |> ".join(["release(n: r)"] * n) or "_"

    # Refusals contain only one call. The right arm is never selected.
    for take in (("true", "false") if accepted else ("true",)):
        flow = f"""~acquire(n: 5): r |> choose(take: {take})
    | left |> {arm(left)}
    | right |> {arm(right)}
"""
        if testing:
            flow = f"""~test(branch {take}) {{
    ~acquire -> main_module.begin()
    ~release -> main_module.record()
    {flow}    ~assert(main_module.releases == 1)
}}
"""
        source += flow
    return source


def compare(work, auto, left, right, accepted, testing):
    label = f"auto={auto} arms={left},{right} test={testing}"
    source = program(left, right, testing, accepted)
    (work / "input.kz").write_text(source)
    emitted = work / "output_emitted.zig"
    emitted.unlink(missing_ok=True)
    cmd = [COMPILER, "--deep-check", "input.kz"]
    if not auto:
        cmd.append("--auto-discharge=disable")
    result = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=300)
    log = result.stdout + result.stderr
    if accepted:
        valid = result.returncode == 0 and "Deep check passed" in log and emitted.is_file()
    else:
        valid = (result.returncode > 0 and "error[KORU030]" in log
                 and ("was not discharged" in log or "Use-after-discharge" in log)
                 and "panic:" not in log and "SIGABRT" not in log)
    if not valid:
        raise ValueError(f"{label} Lean accepted={accepted}\n{source}\n{log}")
    if accepted:
        run = subprocess.run(["zig", "test" if testing else "run", emitted.name],
                             cwd=work, capture_output=True, text=True, timeout=300)
        output = run.stdout + run.stderr
        if testing:
            passed = all(output.count(f"test.branch {take}...OK") == 1
                         for take in ("true", "false"))
        else:
            passed = output.splitlines() == ["real release 5"] * 2
        if run.returncode or not passed:
            raise ValueError(f"{label} runtime mismatch\n{output}")
    print(label, "accepted" if accepted else "refused", flush=True)


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        for row in oracle(work):
            for testing in (False, True):
                compare(work, *row, testing)
