"""From the Koru root: python3 -B probes/rive-temporal/check.py [--preview /tmp/replay.html]

Requires the sibling koru-rive checkout, its macOS debug archives, Zig and
an existing local koruc. Everything compiled here lives in a temporary tree.
"""
import argparse
from copy import deepcopy
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from import_riv import ROOT, RIVE, decode, generate

HSM = RIVE / "probes/hsm"
FIXTURE = RIVE / "probes/temporal/tests/router-order"
ASSET = Path("rive-cpp/tests/unit_tests/assets/state_action_vm_sync.riv")
# check_reversal imports the sibling helper as 'check', also this script's stem.
sys.path.insert(0, str(HSM))
import check as router
import check_reversal as reversal


def equal(got, expected, context):
    if got != expected:
        raise ValueError((context, got, expected))


def build(work, source, extension="k"):
    entry = f"input.{extension}"
    (work / entry).write_text(source)
    subprocess.run([ROOT / "zig-out/bin/koruc", "build", entry], cwd=work,
                   env=dict(os.environ, KORU_STDLIB=str(ROOT / "koru_std")), check=True)
    return work / "a.out"


def driver(caller):
    # Reuse the consumer's actual tick, with the observer's command protocol.
    header, _, _ = caller.partition("\ntick(ms: 0.0)")
    return "import std/string\n" + header + """
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> if(n == -1)
        | then |> app/state_action_vm_sync:state-enter.store.main.go(instance: 0)
        | else |> if(n == -2)
            | then |> app/state_action_vm_sync:transition-end.store.main.go(instance: 0)
            | else |> tick(ms: @as(f64, @floatFromInt(n)))
    | err _ |> std/io:print.ln("invalid sample")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")
"""


def compare(exe, observer, commands, name):
    observed = router.observe(observer, commands)
    names = ("idle", "mid", "done")
    expected = [f"{names[a]} {bool(b)} {names[c]} {bool(d)}".lower()
                for a, b, c, d in observed]
    actual = router.replay(exe, commands)
    equal(actual, expected, name)
    return actual


def routers(work):
    decoded = decode(RIVE / ASSET)
    source = generate(decoded)
    module = work / "state_action_vm_sync.kz"
    module.write_text(source)
    caller = (FIXTURE / "input.k").read_text()
    exe = build(work, caller)
    equal(router.replay(exe, []), (FIXTURE / "expected.txt").read_text().splitlines(),
          "unchanged router-order caller")
    links = subprocess.check_output(["otool", "-L", exe], text=True).splitlines()[1:]
    equal([line.split()[0] for line in links], ["/usr/lib/libSystem.B.dylib"], "headless links")
    emitted = (work / "output_emitted.zig").read_text().lower()
    for dependency in ("coregraphics", "metal.framework", "rive_cpp", "renderer"):
        if dependency in emitted:
            raise ValueError(f"unexpected renderer reference: {dependency}")
    print("Unchanged caller matched, including a fresh instance. Links only libSystem.", flush=True)

    # Keep unsupported data available, never generate a partial machine.
    bad = deepcopy(decoded)
    action = next(o for o in bad["objects"] if o["type_name"] == "ListenerViewModelChange")
    action["props"][0]["value"]["uint"] = 5  # state exit
    try:
        generate(bad)
    except ValueError as error:
        if "unsupported state flags 5" not in str(error):
            raise
    else:
        raise ValueError("accepted unsupported state exit")

    observer = router.reference(work)
    exe = build(work, driver(caller))
    for name, commands in router.CASES.items():
        compare(exe, observer, commands, name)
    print("Matched all eight Rive schedules", flush=True)
    traces = {}
    late = []
    for n in range(100):
        steps = [n, 100-n] if n else [100]
        commands = [0, -2, 0, *steps, 0, 1]
        rows = compare(exe, observer, commands, steps)
        equal(rows[-2], rows[-3], "zero advance")
        equal(rows[-1], "idle false done true", "101 ms")
        if rows[-3] == "idle false mid false":
            late.append(n)
        traces[n] = dict(steps=steps, rows=rows)
    equal(late, [2, 6, 9, 13, 20, 40, 47, 53, 60, 80, 87, 91, 94, 98], "split boundary")
    print("Matched unsplit and 99 split advances, including 14 late finishes", flush=True)

    # Change the binary, then decode again. Both players read the same bytes.
    changed = work / ASSET
    changed.parent.mkdir(parents=True)
    binary = (RIVE / ASSET).read_bytes()
    edits = [
        # Property 158 (duration). Confirm the changed clock with 49 + 2 ms.
        ("50 ms mix", "9e 01 64 00", "9e 01 32 00", 1, [0, -2, 16, 49, 2],
         ["idle false mid false", "idle false done true"]),
        # ListenerAction.flags = transition start. Same state, earlier VM write.
        ("start action", "e7 03 d4 07 03", "e7 03 d4 07 02", 1, [0, -2, 16, 96, 5],
         ["idle false mid true", "idle false mid true", "idle false done true"]),
        # Both actions assign false. Any State must win over the done edge.
        ("false writes", "d8 03 fa 04 01", "d8 03 fa 04 00", 2, [0, -1, -2, 16, 96, 5],
         ["idle false mid false", "idle false mid false", "idle false idle false"]),
    ]
    for name, old, new, count, commands, suffix in edits:
        field = bytes.fromhex(old)
        equal(binary.count(field), count, name)
        changed.write_bytes(binary.replace(field, bytes.fromhex(new)))
        module.write_text(generate(decode(changed)))
        exe = build(work, driver(caller))
        with patch.object(router, "ROOT", work):
            rows = compare(exe, observer, commands, name)
        equal(rows[-len(suffix):], suffix, name)
        print(f"Both players followed asset edit: {name}", flush=True)
    return traces


def motion(work):
    # This separate control is hand-authored Koru, not generated from the
    # three motion files. Keep Rive's phase, reset blend and easing rules.
    source = (HSM / "reversal.kz").read_text()
    source = router.edit(source, "std/signal:pole(previous: seed, sample: target, alpha: w * fraction)",
                         "std/signal:sample(start: seed, target, weight: w * fraction)")
    source = router.edit(source, "std/signal:pole(previous: origin, sample: target, alpha: w)",
                         "std/signal:sample(start: origin, target, weight: w)")
    observer = router.reference(work, "reversal.cpp")
    refs = {name: reversal.observe(observer, seq) for name, seq in reversal.CASES.items()}
    exe = build(work, source, "kz")
    reversal.compare(exe, refs)
    seq = reversal.CASES["upstream"]
    samples = reversal.run(exe, seq)
    wrong = router.edit(source, "ticks, seconds): p",
                        "ticks: if (track[i].active != track[i].request) 0 else ticks, seconds): p")
    skipped = reversal.run(build(work, wrong, "kz"), seq)
    misses = [i for i, (a, b) in enumerate(zip(refs["upstream"], skipped, strict=True))
              if abs(a[0]-b[0]) > reversal.LIMIT]
    equal(misses, list(range(16, 46)), "skipped outgoing interval")
    return dict(koru=samples, rive=refs["upstream"], wrong=skipped)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preview", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        traces = routers(Path(tmp))
    with TemporaryDirectory() as tmp:
        samples = motion(Path(tmp))
    if args.preview:
        template = Path(__file__).with_name("replay.html").read_text()
        data = json.dumps(dict(traces=traces, motion=samples), allow_nan=False)
        args.preview.write_text(template.replace("/*DATA*/null", data))
    print("Headless comparison passed")
