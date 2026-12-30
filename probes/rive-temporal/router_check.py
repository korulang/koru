"""Run the store-backed oracle. Add --tracks-only [PATH_TO_TRACK_CHECK_PY]
to include the other worktree's check.py --tracks-only without copying it.
"""
import argparse
from copy import deepcopy
import os
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from router_hsm import generate
from import_riv import RIVE, decode

# check.py loads the sibling hsm/check.py under the name 'check'.
suite = runpy.run_path(str(Path(__file__).with_name("check.py")))
router = suite["router"]
asset = suite["ASSET"]
equal = suite["equal"]
compare = suite["compare"]
DRIVER = Path(__file__).with_name("router_driver.k").read_text()


def expanded(binary):
    # Fourth animation on TransitionEnd. State 5 now enters hop, then
    # goes to state 6 (done) with a 50 ms mix that clears ready at end.
    marker = b'\x1f\x37\x04done\x3b\x01\x00'
    start, sep, rest = binary.rpartition(marker)
    done = bytes.fromhex("3d 95 01 02 00")
    equal(rest[-len(done):], done, "final pose")
    action = bytes.fromhex("d8 03 fa 04 00 00 bf 03 ca 04 fa 04 cb 04 01 cc 04 02 00 01 00 e7 03 d4 07 03 00")
    return (start + sep + b'\x1f\x37\x03hop\x3b\x01\x00' + rest[:-len(done)]
            + bytes.fromhex("3d 95 01 03 00 41 97 01 06 9e 01 32 00") + action + done)


def reject(decoded, reason):
    try:
        generate(decoded)
    except ValueError as error:
        if reason not in str(error):
            raise
    else:
        raise ValueError(f"expected rejection: {reason}")


def check(work):
    module = work / "state_action_vm_sync.kz"
    decoded = decode(RIVE / asset)
    bad = deepcopy(decoded)
    bad["objects"][-1]["props"][0]["value"]["uint"] = 99
    reject(bad, "invalid animation")
    bad = deepcopy(decoded)
    action = next(o for o in bad["objects"] if o["type_name"] == "ListenerViewModelChange")
    action["props"][0]["value"]["uint"] = 5
    reject(bad, "unsupported state flags")
    # done -> mid -> done loops while ready is set. Reject before emission.
    bad = deepcopy(decoded)
    bad["objects"].append({"type_name": "StateTransition",
                           "props": [{"key": 151, "value": {"uint": 4}}]})
    reject(bad, "non-settling router")
    module.write_text(generate(decoded, capacity=2))
    exe = suite["build"](work, DRIVER)
    commands = [0, -2, 16, 99, -5, -6, -2, -3, 101, -6, -2, 0, 100]
    equal(router.replay(exe, commands), [
        "idle false idle false", "idle false mid false", "idle false mid false",
        "mid false", "idle false idle false", "done true", "idle false mid false",
        "idle false done true"], "reuse with a live peer")
    stale = subprocess.run([exe], cwd=work, input="-3\n-4\n", capture_output=True, text=True)
    if not stale.returncode or "stale row handle" not in stale.stderr + stale.stdout:
        raise ValueError(stale)
    print("Matched take, reuse, independent peer and stale handle rejection", flush=True)
    observer = router.reference(work)
    for name, commands in router.CASES.items():
        compare(exe, observer, commands, name)
    compare(exe, observer, [-1, -2, 0, 100, -1, -2, 0], "trigger before first advance")
    late = []
    for n in range(100):
        steps = [n, 100-n] if n else [100]
        rows = compare(exe, observer, [0, -2, 0, *steps, 0, 1], steps)
        if rows[-3] == "idle false mid false":
            late.append(n)
    equal(late, [2, 6, 9, 13, 20, 40, 47, 53, 60, 80, 87, 91, 94, 98], "split boundary")
    print("Matched eight schedules, pre-advance triggers and 100 timing partitions", flush=True)

    # The incoming mid -> hop guard sees the first end write immediately.
    # The unconditional hop -> done edge starts its own clock at zero.
    # Its end write makes Any State return to idle on that same advance.
    changed = work / asset
    changed.parent.mkdir(parents=True)
    changed.write_bytes(expanded((RIVE / asset).read_bytes()))
    module.write_text(generate(decode(changed), capacity=2))
    exe = suite["build"](work, DRIVER)
    with patch.object(router, "ROOT", work):
        rows = compare(exe, observer, [0, -2, 16, 99, 2, 49, 2, 0], "second mix")
    equal(rows[2:6], ["idle false mid false", "idle false done true",
                      "idle false done true", "idle false idle false"], "second mix boundaries")
    print("Matched four-pose graph with a second timed edge and end write", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tracks-only", type=Path, nargs="?",
                        const=RIVE.parent / "koru-rive-temporal/probes/rive-temporal/check.py")
    args = parser.parse_args()
    if args.tracks_only:
        script = args.tracks_only.resolve()
        root = script.parents[2]
        subprocess.run([sys.executable, "-B", script, "--tracks-only"], cwd=root,
                       env=dict(os.environ, KORU_ROOT=str(root), KORU_STDLIB=str(root / "koru_std")),
                       check=True)
    with TemporaryDirectory() as tmp:
        check(Path(tmp))
