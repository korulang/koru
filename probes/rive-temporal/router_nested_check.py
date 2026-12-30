"""Oracle for the store-backed nested-HSM importer.

Compares the generated nested_vm_sync.kz module against live rive-cpp
(router_nested_observe.cpp) on shared trigger/boolean schedules: nested
machines, settle boundaries, peer instances, take reuse and stale handles.

Run from the Koru root: python3 -B probes/rive-temporal/router_nested_check.py
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from import_riv import ROOT, decode
from router_hsm import generate

HERE = Path(__file__).resolve().parent
FIXTURE = HERE / "fixtures" / "nested_vm_sync"
sys.path.insert(0, str(FIXTURE))
from extract import sanitize  # noqa: E402
ASSET = FIXTURE / "nested_vm_sync.riv"
OBSERVER = HERE / "router_nested_observe.cpp"
DRIVER = HERE / "router_nested_driver.k"
RIVE = ROOT.parent / "koru-rive" / "rive-cpp"
CASES = {
    "first fire": [0, -2, 200, 200, 200],
    "settle split": [0, -2, 50, 50, 50, 50],
    "refire": [0, -2, 200, -2, 200, -2, 200],
    "refire tight": [0, -2, 120, -2, 120, -2, 120],
    "zero delta": [0, -2, 0, 200, 0],
    "trigger before advance": [-2, 0, 200],
    "quiet": [0, 300, 100],
    "fires back to back": [0, -2, -2, 200],
}


def equal(got, expected, context):
    if got != expected:
        raise ValueError((context, got, expected))


def build(work, source, extension="k"):
    entry = f"input.{extension}"
    (work / entry).write_text(source)
    subprocess.run([ROOT / "zig-out/bin/koruc", "build", entry], cwd=work,
                   env=dict(os.environ, KORU_STDLIB=str(ROOT / "koru_std")), check=True)
    return work / "a.out"


def reference(work):
    exe = work / "nested_observe"
    libs = ["rive", "rive_yoga", "rive_harfbuzz", "rive_sheenbidi", "miniaudio", "luau_vm"]
    subprocess.run([
        "c++", "-std=c++17", "-fno-rtti", "-I", RIVE / "include", "-I", RIVE,
        "-I", RIVE / "renderer/include", OBSERVER,
        RIVE / "utils/no_op_factory.cpp", RIVE / "src/renderer.cpp",
        *(RIVE / f"out/debug/lib{x}.a" for x in libs),
        "-framework", "CoreFoundation", "-framework", "CoreText",
        "-framework", "CoreGraphics", "-framework", "Foundation", "-o", exe
    ], cwd=RIVE, check=True)
    return exe


def replay(exe, commands):
    return subprocess.check_output([str(exe)], input="".join(f"{n}\n" for n in commands),
                                   text=True).splitlines()


def observe(observer, commands):
    rows = {}
    out = subprocess.check_output([str(observer), str(ASSET)],
                                  input="".join(f"{n}\n" for n in commands),
                                  text=True).splitlines()
    for line in out:
        tick, pose0, pose1, pose2, ready = line.split()
        rows[int(tick)] = (pose0, pose1, pose2, "true" if ready == "1" else "false")
    count = sum(n >= 0 for n in commands)
    if len(rows) != count or sorted(rows) != list(range(count)):
        raise ValueError(rows)
    return [rows[t] for t in range(count)]


def compare(exe, observer, commands, name):
    expected = [" ".join(row) for row in observe(observer, commands)]
    actual = replay(exe, commands)
    equal(actual, expected, name)
    return actual


def check(work):
    module = work / "nested_vm_sync.kz"
    module.write_text(generate(sanitize(decode(ASSET)), capacity=8))
    exe = build(work, DRIVER.read_text())
    commands = [0, -2, 16, 99, -5, -6, -2, -3, 101, -6, -2, 0, 100]
    equal(replay(exe, commands), [
        "main-idle childa-idle childb-idle false",
        "main-live childa-done childb-mid true",
        "main-live childa-done childb-mid true",
        "peer main-live childa-done childb-mid true",
        "main-idle childa-idle childb-idle false",
        "peer main-live childa-done childb-mid true",
        "main-live childa-done childb-mid true",
        "main-live childa-done childb-mid true"], "reuse with a live peer")
    stale = subprocess.run([exe], cwd=work, input="-3\n-4\n", capture_output=True, text=True)
    if not stale.returncode or "stale row handle" not in stale.stderr + stale.stdout:
        raise ValueError(stale)
    print("Matched take, reuse, independent peer and stale handle rejection", flush=True)

    observer = reference(work)
    for name, commands in CASES.items():
        compare(exe, observer, commands, name)
    print(f"Matched {len(CASES)} nested schedules against live rive-cpp", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()
    with TemporaryDirectory() as tmp:
        check(Path(tmp))
