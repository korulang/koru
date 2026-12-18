"""Run with python3 odin.py [--seed N] [--controls] [--fstar].

Needs a built koruc, Odin, Bend 2.0.5, F* with Custard, Lean 4.25.0, Zig and a POSIX C toolchain.
ODIN, BEND, FSTAR and KORUC can point at local binaries. Run only trusted sources.
Use --source to test another self-contained package pixel with the same
contextless invert_byte(i32) -> i32 contract. The Koru executable is test-only.
F* verification and C extraction run at build time. --fstar also reads invert|fstar from the compiled tree and checks recorded Odin
results using FSTAR or fstar.exe on PATH. The body is an expression over value.
"""
import argparse
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
ODIN = os.environ.get("ODIN", "odin")


def build(work, source, pixel, expected_error=None):
    work.mkdir()
    (work / "input.k").write_text(source)
    (work / "pixel.odin").write_text(pixel)
    for name in ("odin_object.py", "libc.odin", "providers.py"):
        shutil.copy(HERE / name, work)
    compiler = os.getenv("KORUC", str(ROOT / "zig-out/bin/koruc"))
    env = dict(os.environ, KORU_STDLIB=str(ROOT / "koru_std"), KORU_PATH=str(ROOT))
    result = subprocess.run([compiler, "input.k"], cwd=work, env=env,
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if expected_error:
        if result.returncode == 0 or expected_error not in result.stdout:
            raise RuntimeError(f"expected {expected_error}\n" + result.stdout)
        print(expected_error)
        return
    if result.returncode:
        raise RuntimeError(result.stdout)
    return work / "a.out"


def prove(work):
    definition = (work / "koru_lean_invert.lean").read_text()
    proof = """
theorem exactInvert (x : Int32) (lo : 0 ≤ x.toInt) (hi : x.toInt ≤ 255) :
    (koru_lean_invert x).toInt = 255 - x.toInt := by
  rw [koru_lean_invert, Int32.toInt_sub, show (255 : Int32).toInt = 255 by decide]
  apply Int.bmod_eq_of_le <;> omega
#print axioms exactInvert
"""
    report = subprocess.check_output(["lean", "+leanprover/lean4:v4.25.0", "--stdin"],
                                     input=definition + proof, text=True)
    if report.strip() != "'exactInvert' depends on axioms: [propext, Quot.sound]":
        raise RuntimeError(report)
    print("Lean proved the emitted definition computes 255 - x for every byte.")


def native_replay(work, pixel, x):
    # No Koru, Lean or linked adapter in this reproduction.
    work.mkdir()
    (work / "pixel.odin").write_text(pixel)
    (work / "main.odin").write_text(f'''package pixel
import "core:fmt"
main :: proc() {{
    fmt.println(invert_byte({x}))
}}
''')
    return int(subprocess.check_output([ODIN, "run", work], cwd=work, text=True))


def invert_body(work, target):
    tree = json.loads((work / "program.ast.json").read_text())
    bodies = [p["body"]["text"] for item in tree["items"]
              if (p := item.get("proc_decl")) and p["module"] == tree["main_module_name"]
              and p["path"]["segments"] == ["invert"] and p["target"] == target]
    if len(bodies) != 1:
        raise ValueError(f"expected one invert|{target} in the entry module")
    return bodies[0]


def verify_observations(work, rows, expected_failure=None):
    # F* sees literals from the run. It has no access to the Odin implementation.
    if len(rows) != 256:
        raise ValueError("expected a complete byte sweep")
    from providers import definition
    spec = definition(invert_body(work, "fstar"))
    cases = []
    for n, (x, o, *_) in enumerate(rows):
        if x != n or type(o) is not int:
            raise ValueError("invalid byte observation")
        cases.append(f"let case_{n} () : Lemma (invert {n}ul == {o}ul) = ()")
    (work / "Pixel.fst").write_text(spec + "\n".join(cases) + "\n")
    proc = subprocess.run([os.getenv("FSTAR", "fstar.exe"), "Pixel.fst"], cwd=work,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if expected_failure:
        if not proc.returncode or expected_failure not in proc.stdout:
            raise RuntimeError(proc.stdout)
        print("F* rejected", expected_failure)
    elif proc.returncode or "All verification conditions discharged" not in proc.stdout:
        raise RuntimeError(proc.stdout)
    else:
        print("F* verified inversion, round-trip and all 256 recorded Odin answers.")


def run(work, args):
    sys.path.insert(0, str(ROOT / "scripts"))
    import differential

    source = (HERE / "input.k").read_text()
    pixel = args.source.read_text()
    rng = random.Random(args.seed)
    events = [rng.randrange(256) for _ in range(1024)] + list(range(256))

    def compare(binary):
        def observe(xs):
            rows = differential.observations(binary, xs, "Koru")
            trace = differential.Trace()
            for x, (n, o, l, c, z, b, f) in zip(xs, rows, strict=True):
                if n != x or any(type(v) is not int for v in (n, o, l, c, z, b, f)):
                    raise ValueError("invalid or reordered observation")
                values = dict(odin=o, lean=l, c=c, zig=z, bend=b, fstar=f)
                trace.evidence.append(values)
                trace.append(None if len(set(values.values())) == 1 else values)
            return trace
        return differential.replay(events, observe)

    binary = build(work / "good", source, pixel)
    prove(binary.parent)
    result = compare(binary)
    if result["status"] != "match":
        print({k: v for k, v in result.items() if k != "original"})
        if result["status"] == "inconclusive":
            raise SystemExit(3)
        if len(result["reduced"]) == 1:
            x = result["reduced"][0]
            print(f"Standalone Odin at {x} returned {native_replay(work / 'native', pixel, x)}")
        raise SystemExit(1)
    print(f"seed={args.seed}  Odin, Lean, C, Zig, Bend 2 and F* agreed on 1024 random bytes and all 256 byte values.")
    if args.fstar:
        rows = differential.observations(binary, list(range(256)), "Koru")
        verify_observations(binary.parent, rows)
    if not args.controls:
        return
    if invert_body(binary.parent, "donkey") != "yeeha, yeeha":
        raise RuntimeError("opaque body lost in the compiled tree")
    selected = source.replace("invert|odin(value: n)", "invert|donkey(value: n)")
    build(work / "selected", selected, pixel,
          expected_error="error: unresolved variant |donkey: no implementation provider for this build")
    faulty = pixel.replace("return 255 - value", "if value == 128 { return 126 }\n    return 255 - value")
    mutant = build(work / "fault", source, faulty)
    mismatch = compare(mutant)
    expected = dict(event=128, odin=126, lean=127, c=127, zig=127, bend=127, fstar=127)
    if mismatch.get("reduced") != [128] or mismatch.get("difference") != expected:
        raise RuntimeError("the injected Odin fault was not isolated at 128")
    print("Reduced injected fault", mismatch["difference"])
    if native_replay(work / "native", faulty, 128) != 126:
        raise RuntimeError("standalone Odin did not reproduce the disagreement")
    print("Standalone Odin reproduced 126 at input 128.")
    if args.fstar:
        verify_observations(mutant.parent, differential.observations(mutant, list(range(256)), "Koru"),
                            expected_failure="invert (128ul <: FStar.UInt32.t) == (126ul <: FStar.UInt32.t)")
    leak = source.replace("    |> release(fd): closed\n", "").replace(
        "status(written, closed)", "status(written, closed: 0)")
    build(work / "leak", leak, pixel,
          expected_error="error[KORU030]: Resource 'fd' obligation <owned!> was not discharged")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--fstar", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--controls", action="store_true")
    mode.add_argument("--source", type=Path, default=HERE / "pixel.odin")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        run(Path(tmp), args)
