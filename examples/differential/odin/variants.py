"""Run python3 variants.py with koruc, Zig, Odin and Bend 2.0.5 available.

The application only calls invert. Its imported library registers the tools.
The test build adds one generated comparison, leaving that call unchanged.
Use absolute paths for KORUC, ODIN and BEND overrides. Run trusted code only.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
KORUC = os.getenv("KORUC", str(ROOT / "zig-out/bin/koruc"))
ENV = dict(os.environ, KORU_STDLIB=str(ROOT / "koru_std"), KORU_PATH=str(ROOT))
ENV.setdefault("BEND", shutil.which("bend") or str(Path.home() / ".bend/bin/bend"))

APPLICATION = """import std/io
import std/build
import std/testing
import native

pub tor invert { value: i32 } -> i32
[pure] proc invert|zig { return 255 - value; }
[pure] proc invert|odin { return invert_byte(value) }
[pure] proc invert|bend { (255 - value : U32) }

[build(fast)]std/build:variants { "input:invert": "odin" }
| configured _ |> _
| skipped _ |> _
| invalid-event _ |> _

invert(value: 128): answer |> std/io:print.ln("answer {{answer:d}}")
"""
COMPARISON = "test.property.equivalent { invert }\n"


def run(work, *args, env=ENV, failure=None):
    result = subprocess.run(args, cwd=work, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if failure is None:
        if result.returncode:
            raise RuntimeError(f"{args}\n{result.stdout}")
    elif not result.returncode or failure not in result.stdout:
        raise RuntimeError(f"expected {failure} from {args}\n{result.stdout}")
    return result.stdout.strip()


def expect(actual, wanted):
    if actual != wanted:
        raise RuntimeError(f"expected {wanted!r}, got {actual!r}")


def compile_app(work, flags, answer, variants, env=ENV):
    run(work, KORUC, "input.k", *flags, env=env)
    expect(run(work, "./a.out"), answer)
    cache = work / ".zig-cache"
    jobs = [json.loads(line) for line in (cache / "koru-objects.jsonl").read_text().splitlines()]
    expect(sorted(j["variant"] for j in jobs), sorted(variants))
    expect(sorted((cache / "koru-links").read_text().splitlines()), sorted(j["symbol"] for j in jobs))
    return {j["variant"]: j for j in jobs}


def comparison(work, flags, jobs):
    # Use the actual linked objects from this fresh directory. Never glob in
    # an old build containing several revisions of the same symbol.
    objects = {}
    for tag, job in jobs.items():
        obj, = (work / ".zig-cache/o").glob("*/" + job["symbol"] + ".o")
        objects[tag] = obj
    test = ["zig", "test", "output_emitted.zig", objects["bend"]]
    report = run(work, *test, objects["odin"])
    if "equivalent invert zig odin bend...OK" not in report:
        raise RuntimeError(report)
    # Keep the generated test and Bend fixed. Change only the Odin object.
    bad = work / "bad.odin"
    bad.write_text((HERE / "pixel.odin").read_text().replace(
        "return 255 - value", "if value == 128 { return 126 }\n    return 255 - value"))
    job = jobs["odin"]
    request = work / "request.json"
    request.write_text(json.dumps(job))
    run(work, *job["command"][:-1], bad, request, "bad.o")
    run(work, *test, "bad.o", failure="expect(zodin128 == odin128)")
    print(f"{flags or 'default'}: Zig, Odin and Bend agreed. Replacing Odin failed at 128.")


def pixel(work):
    (work / "koru.json").write_text(json.dumps({"paths": {"std": ENV["KORU_STDLIB"], "native": str(HERE / "native")}}))
    source = work / "input.k"
    source.write_text(APPLICATION)
    missing = dict(ENV, ODIN=str(work / "missing-odin"), BEND=str(work / "missing-bend"))
    compile_app(work, [], "answer 127", [], missing)
    fast = ["--build=fast"]
    report = run(work, KORUC, "input.k", "deps", *fast, env=missing)
    if "  odin " not in report or "(not found)" not in report or "  bend " in report:
        raise RuntimeError(report)
    run(work, KORUC, "input.k", *fast, env=missing, failure="|odin needs")
    # Distinguishable control for the same bare call.
    source.write_text(APPLICATION.replace("255 - value;", "256 - value;"))
    compile_app(work, [], "answer 128", [])
    compile_app(work, fast, "answer 127", ["odin"])
    print("Bare call selected Zig then Odin. Only the selected provider required a tool.")
    source.write_text(APPLICATION + COMPARISON)
    report = run(work, KORUC, "input.k", "deps")
    for name in ("odin", "bend"):
        if not any(line.startswith(f"  {name} ") and "✓" in line for line in report.splitlines()):
            raise RuntimeError(report)
    for flags in ([], fast):
        jobs = compile_app(work, flags, "answer 127", ["odin", "bend"])
        comparison(work, flags, jobs)


def arithmetic(work):
    # A second package and signature, using the very same provider file.
    (work / "math.odin").write_text("""package arithmetic

subtract :: proc "contextless" (left, right: i32) -> i32 {
    return left - right
}
""")
    command = ["python3", str(HERE / "odin_object.py"), "./math.odin"]
    (work / "input.k").write_text("""import std/io
import std/build
import std/target
std/target:target(odin) { "emitter": "emit-object", "command": COMMAND }

pub tor difference { left: i32, right: i32 } -> i32
proc difference|zig { return left - right; }
proc difference|odin { return subtract(left, right) }

std/build:variants { "input:difference": "odin" }
| configured _ |> _
| skipped _ |> _
| invalid-event _ |> _

difference(left: 8, right: 21): a |> std/io:print.ln("{{a:d}}")
difference(left: 21, right: 8): b |> std/io:print.ln("{{b:d}}")
""".replace("COMMAND", json.dumps(command)))
    compile_app(work, [], "-13\n13", ["odin"])
    print("Independent Odin package returned -13 and 13 with operands reversed.")


if __name__ == "__main__":
    for case in (pixel, arithmetic):
        with tempfile.TemporaryDirectory() as tmp:
            case(Path(tmp))
