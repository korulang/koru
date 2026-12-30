"""Generate headless Koru routers or selected transform tracks.

Example: python3 -B import_riv.py focus_bounds_moving_host.riv --track Main Slide 2
exports main.timeline.slide.slot-2.x and .y. Pass local ms, base and mix.
Each selection projects only its target slot. Linear and held columns
require whole-millisecond keys. The host owns transport and composition.

Run with a sibling koru-rive checkout and Zig 0.15. Redirect stdout to
<asset-stem>.kz beside the Koru caller. Supports the state_action_vm_sync
graph shape with two fixed identities (0 and 1) per board, one trigger,
one Boolean, and an entry or timed transition action. Inputs are trusted
local assets. Advance with nonnegative milliseconds.
Only the decoder sees the asset. Unsupported records stop generation before
anything is printed. The original binary remains the source of truth.
"""
import argparse
import json
import math
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
RIVE = ROOT.parent / "koru-rive"
DECODER = r"""
const std = @import("std");
const rive = @import("rive");
pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "source.riv", 1 << 24);
    const file = rive.decode(alloc, bytes) orelse return error.InvalidRive;
    try std.fs.File.stdout().writeAll(try std.json.Stringify.valueAlloc(alloc, file, .{}));
}
"""


def decode(asset):
    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / "source.riv").write_bytes(asset.read_bytes())
        (work / "decode.zig").write_text(DECODER)
        data = subprocess.check_output([
            "zig", "run", "--dep", "rive", "-Mroot=decode.zig",
            f"-Mrive={RIVE / 'rive/rive_core.zig'}",
        ], cwd=work)
        return json.loads(data)


def alias(name):
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*(?:[ _-][A-Za-z0-9]+)*", name):
        raise ValueError(f"unsupported name {name!r}")
    return re.sub(r"(?<=[a-z0-9])(?=[A-Z])|[ _]", "-", name).lower()


class Reader:
    """Recognize the supported graph explicitly, including action ownership."""

    def __init__(self, decoded):
        self.objects = decoded["objects"]
        self.index = 0

    def peek(self):
        if self.index < len(self.objects):
            return self.objects[self.index]["type_name"]
        return "EOF"

    def take(self, kind, required=None, optional=()):
        i = self.index
        if self.peek() != kind:
            raise ValueError(f"object {i}: expected {kind}, found {self.peek()}")
        self.index += 1
        props = self.objects[i]["props"]
        fields = {p["key"]: next(iter(p["value"].values())) for p in props}
        required = required or {}
        if (len(fields) != len(props) or fields.keys() - required.keys() - set(optional)
                or any(fields.get(k) != v for k, v in required.items())):
            raise ValueError(f"object {i} {kind}: unsupported fields {fields!r}")
        return fields

    def name(self, kind, key, required=None, optional=()):
        fields = self.take(kind, required, [key, *optional])
        name = fields.get(key, "")
        try:
            alias(name)
        except ValueError as error:
            raise ValueError(f"object {self.index - 1}: {error}") from error
        return name

    def schema(self):
        self.take("Backboard")
        vm = self.name("ViewModel", 557)
        trigger = self.name("ViewModelPropertyTrigger", 557)
        bit = self.name("ViewModelPropertyBoolean", 557)
        if alias(trigger) == alias(bit):
            raise ValueError(f"VM field collision: {trigger!r}, {bit!r}")
        self.take("ViewModelInstance", {566: 0}, [4])
        self.take("ViewModelInstanceTrigger", {5: 0, 554: 0})
        self.take("ViewModelInstanceBoolean", {5: 0, 554: 1})
        return alias(vm), alias(trigger), alias(bit)

    def guard(self, trigger=False, value=False):
        self.take("TransitionViewModelCondition", {650: 1} if trigger else {})
        kind = "Trigger" if trigger else "Boolean"
        self.take("BindableProperty" + kind)
        self.take("DataBindContext", {586: 686 if trigger else 634,
                                      588: "\x00\x00" if trigger else "\x00\x01"})
        self.take("TransitionPropertyViewModelComparator")
        self.take("TransitionValue" + kind + "Comparator", {647: True} if value else {})

    def action(self, parent):
        write = self.take("BindablePropertyBoolean", optional=[634])
        self.take("DataBindContext", {586: 634, 587: 1, 588: "\x00\x01"})
        flags = self.take("ListenerViewModelChange", optional=[980]).get(980)
        # ParentKind occupies bits 1..2. Bit zero selects start/end.
        allowed = (2, 3) if parent == "transition" else (4,)
        if flags not in allowed:
            raise ValueError(f"object {self.index - 1}: unsupported {parent} flags {flags}")
        return ("end" if flags & 1 else "start"), int(write.get(634, False))

    def board(self):
        board = self.name("Artboard", 4, {583: 0}, [7, 8])
        labels = [self.name("LinearAnimation", 55, optional=[59]) for _ in range(3)]
        machine = self.name("StateMachine", 55)
        layer = self.name("StateMachineLayer", 138)
        # State IDs follow authored order. Require the fallback to target
        # the entry pose, ahead of trigger selection on Any State.
        self.take("EntryState")
        self.take("StateTransition", {151: 3})
        self.take("AnyState")
        self.take("StateTransition", {151: 3})
        self.guard()
        any_trigger = self.peek() == "StateTransition"
        if not any_trigger:
            self.take("ExitState")
            self.take("AnimationState", {149: 0})
        edge = self.take("StateTransition", {151: 4}, [158])
        duration = edge.get(158, 0)
        if duration:
            when, value = self.action("transition")
        self.guard(trigger=True)
        if any_trigger:
            self.take("ExitState")
            self.take("AnimationState", {149: 0})
        self.take("AnimationState", {149: 1})
        if not duration:
            when, value = self.action("state")
        self.take("StateTransition", {151: 5})
        self.guard(value=True)
        self.take("AnimationState", {149: 2})
        return board, machine, layer, labels, any_trigger, duration, when, value


MIX = """
// Rive advances a binary32 phase. Do not round to an integer marker.
~tor mix-phase { phase: f64, ms: f64, duration: f64 } -> f64
~proc mix-phase|zig {
    if (!(ms >= 0)) @panic("expected nonnegative milliseconds");
    const seconds = @as(f32, @floatCast(ms)) / 1000.0;
    const length = @as(f32, @floatCast(duration)) / 1000.0;
    return @min(1.0, @as(f32, @floatCast(phase)) + seconds / length);
}
"""


def emit(schema, number, board, machine, layer, labels, any_trigger, duration, when, value):
    vm, trigger, bit = schema
    prefix = alias(board)
    store = f"{prefix}.store.{vm}"
    advance = f"{prefix}.hsm.{alias(machine)}"
    grid = f"router{number}"
    row = grid + "[instance]"
    idle, middle, done = labels
    # A transition can block the next decision. Its triggering interval
    # belongs to the outgoing pose. Time passes only in the advance call.
    tick = ""
    start = f"std/grid:stored {{ {row}.state: 1, {row}.pending: 0 }}"
    write = f"std/grid:stored {{ {row}.flag: {value} }}"
    if when == "start":
        start += f"\n        |> {write}"
    if duration:
        finish = f"\n                |> {write}" if when == "end" else ""
        tick = f"""
~tor {prefix}-tick {{ instance: i64, ms: f64 }}
~{prefix}-tick = if({row}.mixing == 1)
    | then |> mix-phase(phase: {row}.phase, ms, duration: {duration}.0): p
        |> std/grid:stored {{ {row}.phase: p }}
        |> if(p >= 1.0)
            | then |> std/grid:stored {{ {row}.mixing: 0 }}{finish}
"""
        start += f"\n        |> std/grid:stored {{ {row}.mixing: 1, {row}.phase: 0.0 }}"
    # In this graph a search can take a trigger then one Boolean edge.
    # The fallback wins on false even if the action just ran.
    source = "" if any_trigger else f" and {row}.state == 0"
    begin = f"{prefix}-tick(instance, ms)\n    |> " if duration else ""
    return f"""
// {board} / {machine} / {layer}. Two fixed fixture identities per artboard.
~std/grid:new({grid}, size: 2) {{ state: 0[i64], pending: 0[i64], flag: 0[i64], mixing: 0[i64], phase: 0.0[f64] }}

~pub tor {store}.{trigger} {{ instance: i64 }}
~{store}.{trigger} = std/grid:stored {{ {row}.pending: 1 }}

~pub tor {store}.{bit} {{ instance: i64 }} -> bool
~{store}.{bit} -> {row}.flag == 1
{tick}
~tor {prefix}-select {{ instance: i64 }}
~{prefix}-select = if({row}.pending == 1 and {row}.mixing == 0{source})
    | then |> {start}

~tor {prefix}-settle {{ instance: i64 }}
~{prefix}-settle = if({row}.mixing == 0)
    | then |> if({row}.flag == 0)
        | then |> std/grid:stored {{ {row}.state: 0 }}
        | else |> if({row}.state == 1)
            | then |> std/grid:stored {{ {row}.state: 2 }}

~pub tor {advance} {{ instance: i64, ms: f64 }} -> string
~{advance} = {begin}{prefix}-select(instance)
    |> std/grid:stored {{ {row}.pending: 0 }}
    |> {prefix}-settle(instance)
    |> if({row}.state == 0)
        | then -> "{idle}"
        | else |> if({row}.state == 1)
            | then -> "{middle}"
            | else -> "{done}"
"""


def generate(decoded):
    reader = Reader(decoded)
    schema = reader.schema()
    boards = {}
    while reader.peek() != "EOF":
        board = reader.board()
        key = alias(board[0])
        if key in boards:
            raise ValueError(f"artboard collision: {boards[key][0]!r}, {board[0]!r}")
        boards[key] = board
    if not boards:
        raise ValueError("no router artboards")
    body = "".join(emit(schema, i, *b) for i, b in enumerate(boards.values()))
    return "~import std/grid\n" + (MIX if any(b[5] for b in boards.values()) else "") + body


# A track request names a single object's local timeline. Transport (speed,
# looping, work area) lives with the caller. The source asset stays intact.
PROPERTIES = {13: "x", 14: "y", 15: "rotation", 16: "scaleX", 17: "scaleY", 18: "opacity"}


def fields(obj):
    return {p["key"]: next(iter(p["value"].values())) for p in obj["props"]}


def tracks(decoded, board, animation, slot):
    objects = decoded["objects"]

    def select(kind, key, name, indices):
        ids = [i for i in indices if objects[i]["type_name"] == kind
               and fields(objects[i]).get(key) == name]
        if len(ids) != 1:
            raise ValueError(f"{kind} {name!r}: expected one match, found {ids}")
        return ids[0]

    def end(start, kinds, stop):
        return next((i for i in range(start+1, stop)
                     if objects[i]["type_name"] in kinds), stop)

    art = select("Artboard", 4, board, range(len(objects)))
    limit = end(art, {"Artboard"}, len(objects))
    anim = select("LinearAnimation", 55, animation, range(art+1, limit))
    meta = fields(objects[anim])
    fps = meta.get(56, 60)
    if not fps or meta.get(376) or meta.keys() - {55, 56, 57, 58, 59, 60, 61, 62, 376}:
        raise ValueError(f"object {anim}: unsupported animation settings {meta}")
    targets = [o for o in objects[art:anim] if o["slot"] == slot]
    if (slot < 0 or len(targets) != 1 or targets[0]["type_name"] not in
            ("Node", "Shape", "NestedArtboard", "Artboard")):
        raise ValueError(f"object {art}: unsupported target slot {slot}")

    stop = end(anim, {"LinearAnimation", "StateMachine"}, limit)
    columns = {}
    selected = False
    prop = None
    for i in range(anim+1, stop):
        obj = objects[i]
        kind, f = obj["type_name"], fields(obj)
        if kind == "KeyedObject":
            selected = f.get(51, 0) == slot
            prop = None
            if selected and f.keys() - {51}:
                raise ValueError(f"object {i}: unsupported object fields {f}")
        elif not selected:
            continue
        elif kind == "KeyedProperty":
            prop = f.get(53)
            if prop not in PROPERTIES or f.keys() != {53} or prop in columns:
                raise ValueError(f"object {i}: unsupported or duplicate property {prop}")
            columns[prop] = []
        elif kind == "KeyFrameDouble" and prop is not None:
            frame = f.get(67, 0)
            ms, remainder = divmod(frame * 1000, fps)
            if remainder:
                raise ValueError(f"object {i}: frame {frame} at {fps} fps needs fractional ms")
            mode = f.get(68, 0)
            value = f.get(70, 0)
            if mode not in (0, 1) or f.keys() - {67, 68, 70} or not math.isfinite(value):
                raise ValueError(f"object {i}: unsupported keyframe {f}")
            keys = columns[prop]
            if keys and keys[-1][0] >= ms:
                raise ValueError(f"object {i}: non-increasing key time {ms}")
            keys.append((ms, value, mode))
        else:
            raise ValueError(f"object {i}: unsupported {kind} in slot {slot}")
    if not columns or not all(columns.values()):
        raise ValueError(f"object {anim}: missing keys for slot {slot}")
    for prop, keys in columns.items():
        # Interpolation belongs to the left key. The last key has no segment.
        if any(k[2] != keys[0][2] for k in keys[1:-1]):
            raise ValueError(f"object {anim}: mixed segment modes on property {prop}")
    return columns


def generate_tracks(decoded, selections):
    lines = ["import std/proto", "import std/tracker", "import std/signal", "",
             "std/proto(Transform) {"]
    lines.extend(f"    {field}: f64" for field in PROPERTIES.values())
    lines.append("}")
    exports = {}
    for index, (board, animation, slot) in enumerate(selections):
        slot = int(slot)
        cols = tracks(decoded, board, animation, slot)
        prefix = f"{alias(board)}.timeline.{alias(animation)}.slot-{slot}"
        if prefix in exports:
            raise ValueError(f"alias collision: {exports[prefix]} and {(board, animation, slot)}")
        exports[prefix] = board, animation, slot
        track = f"pose-{index}"
        lines += ["", f"// {board} / {animation} / slot {slot} in local milliseconds",
                  f"std/tracker({track}, on: Transform) {{"]
        header = ["ms"]
        rows = {}
        for prop, keys in cols.items():
            header.append(PROPERTIES[prop] + (" linear" if keys[0][2] else " step"))
            for ms, value, _ in keys:
                rows.setdefault(ms, {})[prop] = str(value)
        lines.append("    " + "    ".join(header))
        for ms, row in sorted(rows.items()):
            lines.append(f"    {ms}    " + "    ".join(row.get(p, ".") for p in cols))
        lines.append("}")
        for prop in cols:
            field = PROPERTIES[prop]
            name = f"{prefix}.{alias(field)}"
            lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                      f"{name} = {track}-{field}(ms): keyed",
                      "    |> std/signal:sample(start: base, target: keyed, weight: mix): value -> value"]
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--track", nargs=3, action="append", metavar=("BOARD", "ANIMATION", "SLOT"),
                        help="select local transform columns instead of routers (repeatable)")
    args = parser.parse_args()
    try:
        decoded = decode(args.asset)
        print(generate_tracks(decoded, args.track) if args.track else generate(decoded), end="")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{args.asset}: {error}\n")
