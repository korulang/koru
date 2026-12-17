"""Run with python3 odin.py [--seed N] [--controls] [--fstar].

Needs a built koruc, Odin, Bend 2, Lean 4.25.0, Zig and a POSIX C toolchain.
ODIN, BEND and KORUC can point at local binaries. Run only trusted sources.
Use --source to test another self-contained package pixel with the same
contextless invert_byte(i32) -> i32 contract. The Koru executable is test-only.
--fstar checks recorded Odin results using FSTAR or fstar.exe on PATH.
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


def emit(pixel, request, output):
    job = json.loads(Path(request).read_text())
    if job["result"] != "i32" or any(p["type"] != "i32" for p in job["params"]):
        raise ValueError("expected i32 arguments and result")
    params = ", ".join(p["name"] + ": i32" for p in job["params"])
    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp, "variant.odin")
        Path(temp, "pixel.odin").write_bytes(Path(pixel).read_bytes())
        source.write_text(f"""package pixel
foreign import libc "system:c"
foreign libc {{
    dup :: proc "c" (fd: i32) -> i32 ---
    exit :: proc "c" (status: i32) ---
}}
@(export)
{job['symbol']} :: proc "c" ({params}) -> i32 {{
    {job['body']}
}}
""")
        subprocess.run([ODIN, "build", temp,
                        "-build-mode:obj", "-no-entry-point", "-o:speed", "-out:" + output],
                       check=True)


def build(work, source, pixel, missing_release=False):
    work.mkdir()
    (work / "input.k").write_text(source)
    (work / "pixel.odin").write_text(pixel)
    shutil.copy(__file__, work / "odin.py")
    compiler = os.getenv("KORUC", str(ROOT / "zig-out/bin/koruc"))
    env = dict(os.environ, KORU_STDLIB=str(ROOT / "koru_std"), KORU_PATH=str(ROOT))
    result = subprocess.run([compiler, "input.k"], cwd=work, env=env,
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if missing_release:
        reason = "error[KORU030]: Resource 'fd' obligation <owned!> was not discharged"
        if result.returncode == 0 or reason not in result.stdout:
            raise RuntimeError("missing release was not diagnosed as expected\n" + result.stdout)
        print(reason)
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


def bend_table(work):
    # A separate process contributes a complete, indexed reference table.
    bend = os.getenv("BEND") or shutil.which("bend") or Path.home() / ".bend/bin/bend"
    source = work / "Invert.bend"
    source.write_text("""import Base

def invert(x: U32) -> U32:
  (255 - x : U32)

def sweep(xs: List<U32>) -> List<U32>:
  match xs:
    case Nil{}:
      []
    case Con{h, t}:
      Con{invert(h), sweep(t)}

def main() -> List<U32>:
  sweep(""" + json.dumps(list(range(256))) + ")\n")
    raw = subprocess.check_output([bend, source], text=True, cwd=work,
                                  env=dict(os.environ, BEND_NO_TELEMETRY="1"))
    table = json.loads(raw)
    if len(table) != 256 or any(type(x) is not int for x in table):
        raise ValueError("invalid Bend observation table")
    return table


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


def verify_observations(work, rows, faulty=False):
    # F* sees literals from the run. It has no access to the Odin implementation.
    spec = r"""module Observed
let invert (x:int{0 <= x /\ x <= 255}) : y:int{0 <= y /\ y <= 255 /\ y + x == 255} =
  255 - x
let roundtrip (x:int{0 <= x /\ x <= 255}) : Lemma (invert (invert x) == x) = ()
"""
    cases = []
    for n, (x, o, *_) in enumerate(rows):
        if x != n or type(o) is not int:
            raise ValueError("invalid byte observation")
        cases.append(f"let case_{n} () : Lemma (invert {n} == {o}) = ()")
    (work / "Observed.fst").write_text(spec + "\n".join(cases) + "\n")
    proc = subprocess.run([os.getenv("FSTAR", "fstar.exe"), "Observed.fst"], cwd=work,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if faulty:
        if not proc.returncode or "invert 128 == 126" not in proc.stdout:
            raise RuntimeError(proc.stdout)
        print("F* rejected the recorded Odin result 126 for input 128.")
    elif proc.returncode or "All verification conditions discharged" not in proc.stdout:
        raise RuntimeError(proc.stdout)
    else:
        print("F* verified inversion, round-trip and all 256 recorded Odin answers.")


def run(work, args):
    sys.path.insert(0, str(ROOT / "scripts"))
    import differential

    source = (HERE / "input.k").read_text()
    pixel = args.source.read_text()
    bend = bend_table(work)
    rng = random.Random(args.seed)
    events = [rng.randrange(256) for _ in range(1024)] + list(range(256))

    def compare(binary):
        def observe(xs):
            rows = differential.observations(binary, xs, "Koru")
            trace = differential.Trace()
            for x, (n, o, l, c, z) in zip(xs, rows, strict=True):
                if n != x or any(type(v) is not int for v in (n, o, l, c, z)):
                    raise ValueError("invalid or reordered observation")
                values = dict(odin=o, lean=l, c=c, zig=z, bend=bend[x])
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
    print(f"seed={args.seed}  Odin, Lean, C, Zig and Bend agreed on 1024 random bytes and all 256 byte values.")
    if args.fstar:
        verify_observations(work, differential.observations(binary, list(range(256)), "Koru"))
    if not args.controls:
        return
    faulty = pixel.replace("return 255 - value", "if value == 128 { return 126 }\n    return 255 - value")
    mutant = build(work / "fault", source, faulty)
    mismatch = compare(mutant)
    expected = dict(event=128, odin=126, lean=127, c=127, zig=127, bend=127)
    if mismatch.get("reduced") != [128] or mismatch.get("difference") != expected:
        raise RuntimeError("the injected Odin fault was not isolated at 128")
    print("Reduced injected fault", mismatch["difference"])
    if native_replay(work / "native", faulty, 128) != 126:
        raise RuntimeError("standalone Odin did not reproduce the disagreement")
    print("Standalone Odin reproduced 126 at input 128.")
    if args.fstar:
        verify_observations(work, differential.observations(mutant, list(range(256)), "Koru"), faulty=True)
    leak = source.replace("    |> release(fd): closed\n", "").replace(
        "status(written, closed)", "status(written, closed: 0)")
    build(work / "leak", leak, pixel, missing_release=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["object"]:
        emit(*sys.argv[2:])
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--seed", type=int, default=42)
        parser.add_argument("--fstar", action="store_true")
        mode = parser.add_mutually_exclusive_group()
        mode.add_argument("--controls", action="store_true")
        mode.add_argument("--source", type=Path, default=HERE / "pixel.odin")
        args = parser.parse_args()
        with tempfile.TemporaryDirectory() as tmp:
            run(Path(tmp), args)
