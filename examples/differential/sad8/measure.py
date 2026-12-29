"""Run with python3 measure.py on Apple Silicon, Zig 0.15.2 and Homebrew LLVM.
Build koruc first. Set KORUC, KORU_PATH and KORU_STDLIB to use an isolated checkout.
The timings measure out-of-line kernel calls, including call overhead, outside Koru.
"""
import csv
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
root = Path(os.getenv("KORU_PATH", here.parents[2])).resolve()
koruc = Path(os.getenv("KORUC", root / "zig-out/bin/koruc")).resolve()
os.environ.setdefault("KORU_STDLIB", str(root / "koru_std"))
llvm = Path("/opt/homebrew/opt/llvm/bin")
work = Path(tempfile.mkdtemp(prefix="sad8-"))
print("Artifacts", work, flush=True)
shutil.copy(here / "input.k", work)
shutil.copy(here / "asm_object.py", work)
os.chdir(work)
run = subprocess.check_call
if platform.machine() != "arm64" or platform.system() != "Darwin":
    raise SystemExit("This measurement uses Apple Silicon and macOS clocks.")
run(["git", "-C", root, "rev-parse", "HEAD"])
run(["zig", "version"])
run([llvm / "clang", "--version"])
run([koruc, "input.k", "--build=metal"])
run(["./a.out"])
if "const selected = main_module.sad8_event.handler__asm_5b_aarch64_5d_(" not in Path("output_emitted.zig").read_text():
    raise RuntimeError("metal profile did not dispatch to assembly")

# Export each original Zig body with the same by-value C ABI as the foreign legs.
source = Path("input.k").read_text()
for name, tag in [("zig", "zig"), ("simd", "zig[simd]")]:
    body = source.split("proc sad8|" + tag + " {", 1)[1].split("\n}", 1)[0]
    Path(name + ".zig").write_text("export fn koru_" + name + "_sad8(a: u64, b: u64) u32 {" + body + "\n}\n")
    run(["zig", "build-obj", name + ".zig", "-O", "ReleaseFast", "-fllvm", "-fstrip",
         "-femit-llvm-ir=" + name + ".ll", "-femit-bin=" + name + ".o"])

# Replay Zig's optimized body under the same clang as the patch. Drop Zig's
# target-specific function attributes from BOTH copies and name numeric SSA ids.
ir = Path("zig.ll").read_text()
body = ir.split("@koru_zig_sad8(i64 %0, i64 %1)", 1)[1].split("{\n", 1)[1].split("\n}", 1)[0]
body = re.sub(r"%(\d+)\b", r"%v\1", body)
start = body.index("  %v27 = tail call <8 x i8> @llvm.umax.v8i8(<8 x i8> %v19, <8 x i8> %v26)")
if any(f"%v{i} = trunc <8 x i64>" not in body[:start] for i in (19, 26)):
    raise RuntimeError("Zig lowering changed. Inspect zig.ll before patching.")
patched = """  %v19 = bitcast i64 %v0 to <8 x i8>
  %v26 = bitcast i64 %v1 to <8 x i8>
""" + body[start:]
for name, instructions in [("replay", body), ("patched", patched)]:
    Path(name + ".ll").write_text("define i32 @" + name + "(i64 %v0, i64 %v1) {\n" + instructions + "\n}\n")

# Reuse Koru's MLIR pipeline, then enable optimization for every IR input.
pipeline = re.search(r'"(--pass-pipeline=builtin.module\(convert-scf-to-cf,[^"]+)"',
                     Path("build_output.zig").read_text())[1]
run([llvm / "mlir-opt", pipeline, "koru_mlir_sad8.mlir", "-o", "lowered.mlir"])
run([llvm / "mlir-translate", "--mlir-to-llvmir", "lowered.mlir", "-o", "mlir.ll"])
flags = [llvm / "clang", "-O3", "-mcpu=native", "-mmacosx-version-min=" + platform.mac_ver()[0], "-Wno-override-module"]
objects = ["zig.o", "simd.o"]
for name in ["replay", "patched", "mlir", "koru_llvm_sad8"]:
    run(flags + ["-c", name + ".ll", "-o", name + ".o"])
    objects.append(name + ".o")
# Inspect the exact object linked by Koru. Compare instruction words only,
# since Mach-O headers and export names differ. Timing below is separate.
job, = [json.loads(line) for line in Path(".zig-cache/koru-objects.jsonl").read_text().splitlines()]
assembly, = Path(".zig-cache/o").glob("*/" + job["symbol"] + ".o")
shutil.copy(assembly, "asm.o")


def instructions(obj):
    dump = subprocess.check_output(["otool", "-t", obj], text=True)
    return [word for line in dump.splitlines()[2:] for word in line.split()[1:]]


words = instructions("asm.o")
if len(words) != 6:
    raise RuntimeError(f"Expected six arm64 instructions, found {words}")
print("Assembly words", *words)
for obj in ["mlir.o", "koru_llvm_sad8.o"]:
    print(obj, "matches assembly" if instructions(obj) == words else "differs from assembly")
for obj in [*objects, "asm.o"]:
    Path(obj + ".asm").write_bytes(subprocess.check_output(["otool", "-tv", obj]))
run(flags + [here / "bench.c", *objects, "-o", "bench"])
with open("samples.csv", "w") as out:
    run(["./bench"], stdout=out)
samples = {}
with open("samples.csv") as data:
    for row in csv.DictReader(data):
        samples.setdefault(row["kernel"], []).append(float(row["ns_per_call"]))
summary = {k: statistics.median(v) for k, v in samples.items()}
print("Median ns/call", summary)
print("Paired replay / patched", statistics.median(a/b for a, b in zip(samples["replay"], samples["patched"])))
Path("medians.json").write_text(json.dumps(summary, indent=2) + "\n")
