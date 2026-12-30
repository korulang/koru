"""Exercise an animated copy of the VM router against rive-cpp, headlessly."""
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from router_check import RIVE, asset, decode, equal, router, suite
from router_hsm import compose


def fixture(binary, target):
    # Give each TransitionEnd pose an actual Node.x track. Keep the original
    # VM, transitions, actions, state indices and 60 fps loop settings.
    head, marker, body = binary.partition(b'TransitionEnd\0')
    if not marker:
        raise ValueError("missing TransitionEnd")
    for label, start, end in [(b'idle', 0, 100), (b'mid', 20, target), (b'done', 70, 20)]:
        animation = b'\x1f\x37' + bytes([len(label)]) + label + b'\x3b\x01\x00'
        equal(body.count(animation), 1, label)
        keys = (bytes.fromhex("19 33 01 00 1a 35 0d 00 1e 44 01 46")
                + struct.pack("<f", start) + bytes.fromhex("00 1e 43 3c 44 01 46")
                + struct.pack("<f", end) + b'\0')
        body = body.replace(animation, animation + keys)
    return head + marker + bytes.fromhex("02 05 00 00") + body


DRIVER = """
import std/io
import std/store
import std/string
import app/scene

std/store:new(ids, capacity: 1) { handle: 0[i64], peer: 0[i64] }
tor fresh {}
fresh = app/scene:transition-end.create(): h |> std/store:stored { ids.handle: h }

tor tick { ms: f64 }
tick = app/scene:transition-end.hsm.state-machine-1(instance: ids.handle, ms): pose
    |> app/scene:transition-end.store.main.ready(instance: ids.handle): ready
    |> app/scene:transition-end.slot-1.x(instance: ids.handle): x
    |> app/scene:transition-end.slot-1.x(instance: ids.handle): repeat
    |> std/io:print.ln("{{ pose:s }} {{ ready:any }} {{ x:f }} {{ repeat:f }}")

fresh()
app/scene:transition-end.create(): other |> std/store:stored { ids.peer: other }
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> if(n == -3)
        | then |> app/scene:transition-end.take(instance: ids.handle) |> fresh()
        | else |> if(n == -2)
            | then |> app/scene:transition-end.store.main.go(instance: ids.handle)
            | else |> tick(ms: @as(f64, @floatFromInt(n)))
    | err _ |> std/io:print.ln("invalid delta")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")
"""


def check(work):
    path = work / "moving.riv"
    original = (RIVE / asset).read_bytes()

    def build(target):
        path.write_bytes(fixture(original, target))
        scene, poses = compose(decode(path), capacity=2)
        (work / "scene.kz").write_text(scene)
        (work / "poses.k").write_text(poses)
        return suite["build"](work, DRIVER)

    ref = router.reference(work, Path(__file__).with_name("router_observe.cpp").resolve())

    def observe(seq):
        return subprocess.check_output([ref, path], text=True,
            input="".join(f"{ms}\n" for ms in seq)).splitlines()

    def compare(exe, seq, expected):
        actual = router.replay(exe, seq)
        equal(len(actual), len(expected), seq)
        errors = []
        for want, got in zip(expected, actual):
            label, bit, x = want.split()
            state, ready, value, repeat = got.split()
            equal((state, ready, value), (label, str(bool(int(bit))).lower(), repeat), seq)
            error = abs(float(value) - float(x))
            if not error <= 0.0001:
                raise ValueError((seq, want, got))
            errors.append(error)
        return errors

    exe = build(120)
    first = [0, 40, -2, 16, 25, 25, 49]
    second = [0, 40, -2, 16, 25, 25, 49, 2, 100]
    normal = observe(second)
    equal([round(float(row.split()[2]), 3) for row in normal],
          [0, 4, 5.6, 11.7, 17.8, 29.756, 70, 65], "outgoing clock and entry reset")
    errors = compare(exe, first + [-3] + second, observe(first) + normal)
    for n in range(100):
        seq = [0, 40, -2, 16, *([n, 100-n] if n else [100]), 0, 1, 125]
        errors.extend(compare(exe, seq, observe(seq)))
    # A changed mid key affects the blend, but neither boundary pose.
    exe = build(220)
    edited = observe(second)
    equal(edited[:3] + edited[-2:], normal[:3] + normal[-2:], "unmixed ticks")
    equal(round(float(edited[4].split()[2]), 3), 20.3, "edited midpoint")
    errors.extend(compare(exe, second, edited))
    print(f"Matched {len(errors)} composed ticks including reuse, max x error {max(errors):.8f}")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        check(Path(tmp))
