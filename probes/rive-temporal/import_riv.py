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
import sys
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


# Transform-component property keys. Props 13/14 live on NodeBase, 15-17 on
# TransformComponentBase, 18 on WorldTransformComponentBase — shared by every
# Node descendant (Shape, Image, Text, Paths, Artboard via LayoutComponent,
# ...). Bones are NOT Nodes in rive's core type tree (SkeletalComponent ->
# TransformComponent): they share 15-18 but store position as RootBone 90/91
# and length as 89 on Bone.
NODE_FIELDS = {13: "x", 14: "y", 15: "rotation", 16: "scaleX", 17: "scaleY",
               18: "opacity"}
BONE_FIELDS = {15: "rotation", 16: "scaleX", 17: "scaleY", 18: "opacity",
               89: "length"}
ROOT_FIELDS = {**BONE_FIELDS, 90: "x", 91: "y"}
NODE_TYPES = ("Node", "Shape", "Ellipse", "Image", "PointsPath", "Text",
              "ScriptedDrawable", "NestedArtboard", "NestedArtboardLeaf",
              "NestedArtboardLayout", "Solo", "LayoutComponent", "Artboard")
TARGET_FIELDS = {t: NODE_FIELDS for t in NODE_TYPES}
TARGET_FIELDS.update({"Bone": BONE_FIELDS, "RootBone": ROOT_FIELDS})
TRANSFORM_FIELDS = tuple(NODE_FIELDS.values())

# Scalar (KeyFrameDouble) properties beyond the transform family. Every entry
# names a float property registered in rive's CoreRegistry, so the oracle can
# read them through the same generated-base accessors apply() dispatches to.
VERTEX_XY = {24: "x", 25: "y"}
GRADIENT_GEOMETRY = {33: "startY", 34: "endX", 35: "endY", 42: "startX",
                     46: "opacity"}
TARGET_FIELDS.update({
    "StraightVertex": {**VERTEX_XY, 26: "radius"},
    "CubicDetachedVertex": {**VERTEX_XY, 84: "inRotation", 85: "inDistance",
                            86: "outRotation", 87: "outDistance"},
    "CubicMirroredVertex": {**VERTEX_XY, 82: "rotation", 83: "distance"},
    "CubicAsymmetricVertex": {**VERTEX_XY, 79: "rotation", 80: "inDistance",
                              81: "outDistance"},
    "TrimPath": {114: "start", 115: "end", 116: "offset"},
    "Feather": {749: "strength", 750: "offsetX", 751: "offsetY"},
    "Stroke": {47: "thickness"},
    "LinearGradient": GRADIENT_GEOMETRY,
    "RadialGradient": GRADIENT_GEOMETRY,
    "LayoutComponent": {**NODE_FIELDS, 7: "width", 8: "height",
                        706: "fractionalWidth"},
    "NestedNumber": {239: "nestedValue"},
    "FollowPathConstraint": {363: "distance"},
    "NestedRemapAnimation": {200: "mix", 202: "time"},
    "Joystick": {299: "x", 300: "y"},
    "GradientStop": {39: "position"},
})

# KeyFrameColor targets: packed-ARGB values interpolated per channel with
# uint8 lround(clamp()) semantics (colorLerp in rive's color.cpp), so they
# cannot ride the scalar tracker/eval path — each emits four channel
# evaluators instead. Props verified against generated *_base.hpp keys.
COLOR_FIELDS = {
    "SolidColor": {37: "color"},
    "GradientStop": {38: "color"},
    "CustomPropertyColor": {836: "color"},
    "ViewModelInstanceColor": {555: "color"},
}
COLOR_TAG = "color"

# InterpolatingKeyFrameBase::interpolationType: 0 holds the left key's value,
# every other value interpolates — with the key's interpolator when prop 69
# names one, linearly otherwise (keyed_property.cpp / keyframe_double.cpp).
SEGMENT_MODES = (0, 1, 2, 4)
# interpolatorId (prop 69) resolves against the artboard's slot space, not the
# object array. Only the two interpolators the corpus puts on transform
# tracks are decoded; anything else fails loudly.
INTERPOLATORS = {
    "CubicEaseInterpolator": ((63, 64, 65, 66), (0.42, 0.0, 0.58, 1.0)),
    "ElasticInterpolator": ((405, 406, 407), (1, 1.0, 1.0)),
}


def fields(obj):
    return {p["key"]: next(iter(p["value"].values())) for p in obj["props"]}


def interpolator(obj, key_index):
    kind = obj["type_name"]
    spec = INTERPOLATORS.get(kind)
    if spec is None:
        raise ValueError(f"object {key_index}: unsupported interpolator {kind}")
    f = fields(obj)
    keys, defaults = spec
    params = []
    for key, default in zip(keys, defaults):
        value = f.get(key, default)
        if isinstance(value, bool) or not isinstance(value, (int, float)) \
                or not math.isfinite(value):
            raise ValueError(f"object {key_index}: bad {kind} parameter {f}")
        params.append(value)
    return (kind,) + tuple(params)


# A track request names a single object's local timeline. Transport (speed,
# looping, work area) lives with the caller. The source asset stays intact.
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
    target_type = targets[0]["type_name"] if len(targets) == 1 else None
    scalar_fields = TARGET_FIELDS.get(target_type) or {}
    color_fields = COLOR_FIELDS.get(target_type) or {}
    prop_fields = {**scalar_fields, **color_fields}
    if slot < 0 or not prop_fields:
        raise ValueError(f"object {art}: unsupported target slot {slot} ({target_type})")

    stop = end(anim, {"LinearAnimation", "StateMachine"}, limit)
    # interpolatorId values are artboard slot ids. First match wins; slot ids
    # are unique within one artboard's object range.
    interps = {}
    for o in objects[art:limit]:
        if o["slot"] >= 0 and o["type_name"].endswith("Interpolator"):
            interps.setdefault(o["slot"], o)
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
            if prop not in prop_fields or f.keys() != {53} or prop in columns:
                raise ValueError(f"object {i}: unsupported or duplicate property {prop}")
            columns[prop] = []
        elif kind == "KeyFrameDouble" and prop is not None \
                and prop not in color_fields:
            frame = f.get(67, 0)
            # Key times are exact in seconds (frame / fps); emit them as
            # fractional milliseconds so 60 fps assets keep their real
            # boundaries. Evaluators take f64 ms; tracker columns still
            # require whole milliseconds (see generate_tracks).
            ms = frame * 1000.0 / fps
            mode = f.get(68, 0)
            value = f.get(70, 0)
            if mode not in SEGMENT_MODES or f.keys() - {67, 68, 69, 70} \
                    or not math.isfinite(value):
                raise ValueError(f"object {i}: unsupported keyframe {f}")
            interp = None
            if 69 in f:
                target = interps.get(f[69])
                if target is None:
                    raise ValueError(f"object {i}: interpolator slot {f[69]} not in artboard {art}")
                interp = interpolator(target, i)
            keys = columns[prop]
            if keys and keys[-1][0] >= ms:
                raise ValueError(f"object {i}: non-increasing key time {ms}")
            keys.append((ms, value, mode, interp))
        elif kind == "KeyFrameColor" and prop is not None \
                and prop in color_fields:
            frame = f.get(67, 0)
            ms = frame * 1000.0 / fps
            mode = f.get(68, 0)
            value = f.get(88, 0)
            if mode not in SEGMENT_MODES or f.keys() - {67, 68, 69, 88} \
                    or not isinstance(value, int) or not 0 <= value <= 0xFFFFFFFF:
                raise ValueError(f"object {i}: unsupported keyframe {f}")
            interp = None
            if 69 in f:
                target = interps.get(f[69])
                if target is None:
                    raise ValueError(f"object {i}: interpolator slot {f[69]} not in artboard {art}")
                interp = interpolator(target, i)
            keys = columns[prop]
            if keys and keys[-1][0] >= ms:
                raise ValueError(f"object {i}: non-increasing key time {ms}")
            keys.append((ms, value, mode, interp))
        else:
            raise ValueError(f"object {i}: unsupported {kind} in slot {slot}")
    if not columns or not all(columns.values()):
        raise ValueError(f"object {anim}: missing keys for slot {slot}")
    return columns, {p: (COLOR_TAG if p in color_fields else scalar_fields[p])
                     for p in columns}


def fnum(value):
    text = format(value, ".17g")
    return text if any(c in text for c in ".eE") else text + ".0"


def segment_expr(left, right, channel=False):
    """Value expression for the open interval (left.ms, right.ms)."""
    t0, value, mode, interp = left
    if mode == 0:
        return fnum(value)
    frac = f"(ms - {fnum(t0)}) / {fnum(right[0] - t0)}"
    if channel:
        # Koru bans calls inside argument position, so eased channel
        # interpolation gets combined procs that transform f and lerp+round
        # in one call rather than nesting __ease-* inside __u8lerp.
        if interp is None:
            return f"__u8lerp(a: {fnum(value)}, b: {fnum(right[1])}, mix: {frac})"
        kind = interp[0]
        if kind == "CubicEaseInterpolator":
            _, x1, y1, x2, y2 = interp
            return (f"__u8lerp-cubic(a: {fnum(value)}, b: {fnum(right[1])}, "
                    f"f: {frac}, x1: {fnum(x1)}, y1: {fnum(y1)}, "
                    f"x2: {fnum(x2)}, y2: {fnum(y2)})")
        if kind == "ElasticInterpolator":
            _, easing, amplitude, period = interp
            return (f"__u8lerp-elastic(a: {fnum(value)}, b: {fnum(right[1])}, "
                    f"f: {frac}, easing: {int(easing)}, "
                    f"amplitude: {fnum(amplitude)}, period: {fnum(period)})")
        raise ValueError(f"unhandled interpolator {kind}")
    if interp is None:
        return f"{fnum(value)} + ({fnum(right[1])} - {fnum(value)}) * {frac}"
    kind = interp[0]
    if kind == "CubicEaseInterpolator":
        _, x1, y1, x2, y2 = interp
        args = f"f: {frac}, from: {fnum(value)}, to: {fnum(right[1])}, " \
               f"x1: {fnum(x1)}, y1: {fnum(y1)}, x2: {fnum(x2)}, y2: {fnum(y2)}"
        return f"__ease-cubic-value({args})"
    if kind == "ElasticInterpolator":
        _, easing, amplitude, period = interp
        args = f"f: {frac}, from: {fnum(value)}, to: {fnum(right[1])}, " \
               f"easing: {int(easing)}, amplitude: {fnum(amplitude)}, period: {fnum(period)}"
        return f"__ease-elastic-value({args})"
    raise ValueError(f"unhandled interpolator {kind}")


def eval_body(keys, channel=False):
    """Nested-if evaluator matching KeyedProperty::apply: a key's own value
    lands on its exact millisecond; easing only runs strictly inside a
    segment, so elastic curves that do not start at zero stay honest.
    channel=True wraps interpolated segments in __u8lerp — the per-channel
    uint8 lerp+round colorLerp performs (hold/exact keys stay raw ints)."""
    decisions = [(f"ms <= {fnum(keys[0][0])}", fnum(keys[0][1]))]
    for i in range(len(keys) - 1):
        decisions.append((f"ms < {fnum(keys[i + 1][0])}",
                          segment_expr(keys[i], keys[i + 1], channel)))
        if i + 1 < len(keys) - 1:
            decisions.append((f"ms <= {fnum(keys[i + 1][0])}", fnum(keys[i + 1][1])))
    tail = fnum(keys[-1][1])

    def render(depth, j):
        cond, val = decisions[j]
        pad = " " * (depth + 4)
        if j == len(decisions) - 1:
            return f"if({cond})\n{pad}| then -> {val}\n{pad}| else -> {tail}"
        child = render(depth + 4, j + 1).split("\n")
        return (f"if({cond})\n{pad}| then -> {val}\n{pad}| else -> {child[0]}\n"
                + "\n".join(child[1:]))

    return render(0, 0)


# Zig-side easing math lives in a .kz companion (same module basename): the
# generated .k cannot carry |zig procs. Ports of rive-cpp
# cubic_interpolator_solver.cpp and elastic_ease.cpp, kept in f32 like the
# reference so oracle deltas stay inside reversal.LIMIT.
EASE_KZ_HELPERS = """\
const std = @import("std");

fn __calc_bezier(t: f32, a1: f32, a2: f32) f32 {
    return (((1.0 - 3.0 * a2 + 3.0 * a1) * t + (3.0 * a2 - 6.0 * a1)) * t +
            (3.0 * a1)) *
           t;
}

fn __get_slope(t: f32, a1: f32, a2: f32) f32 {
    return 3.0 * (1.0 - 3.0 * a2 + 3.0 * a1) * t * t +
           2.0 * (3.0 * a2 - 6.0 * a1) * t + (3.0 * a1);
}

fn __bezier_t(x: f32, x1: f32, x2: f32) f32 {
    var values: [11]f32 = undefined;
    for (0..11) |i| {
        values[i] = __calc_bezier(@as(f32, @floatFromInt(i)) * @as(f32, 0.1), x1, x2);
    }
    var interval_start: f32 = 0.0;
    var sample: usize = 1;
    while (sample != 10 and values[sample] <= x) : (sample += 1) {
        interval_start += @as(f32, 0.1);
    }
    sample -= 1;
    const dist = (x - values[sample]) / (values[sample + 1] - values[sample]);
    var guess: f32 = interval_start + dist * @as(f32, 0.1);
    const initial_slope = __get_slope(guess, x1, x2);
    if (initial_slope >= 0.001) {
        for (0..4) |_| {
            const slope = __get_slope(guess, x1, x2);
            if (slope == 0.0) return guess;
            guess -= (__calc_bezier(guess, x1, x2) - x) / slope;
        }
        return guess;
    } else if (initial_slope == 0.0) {
        return guess;
    }
    var ab: f32 = interval_start + @as(f32, 0.1);
    var current_t: f32 = 0.0;
    var current_x: f32 = 0.0;
    var i: usize = 0;
    while (true) {
        current_t = interval_start + (ab - interval_start) / 2.0;
        current_x = __calc_bezier(current_t, x1, x2) - x;
        if (current_x > 0.0) {
            ab = current_t;
        } else {
            interval_start = current_t;
        }
        i += 1;
        if (@abs(current_x) <= 0.0000001 or i >= 10) break;
    }
    return current_t;
}

fn __elastic_actual_amplitude(amplitude: f32, s: f32, time: f32) f32 {
    if (amplitude < 1.0) {
        const t = @abs(s);
        const abs_time = @abs(time);
        if (abs_time < t) {
            const l = abs_time / t;
            return amplitude * l + (1.0 - l);
        }
    }
    return amplitude;
}

fn __elastic_transform(factor: f32, easing: u64, amplitude: f32, period: f32) f32 {
    const p = if (period == 0.0) @as(f32, 0.5) else period;
    const s = if (amplitude < 1.0)
        p / 4.0
    else
        p / (2.0 * @as(f32, std.math.pi)) * std.math.asin(@as(f32, 1.0) / amplitude);
    const two_pi_over_p = 2.0 * @as(f32, std.math.pi) / p;
    switch (easing) {
        0 => {
            const time = factor - 1.0;
            const aa = __elastic_actual_amplitude(amplitude, s, time);
            return -(aa * std.math.pow(f32, 2.0, 10.0 * time) *
                     @sin((-time - s) * two_pi_over_p));
        },
        2 => {
            const time = factor * 2.0 - 1.0;
            const aa = __elastic_actual_amplitude(amplitude, s, time);
            if (time < 0.0) {
                return -0.5 * aa * std.math.pow(f32, 2.0, 10.0 * time) *
                       @sin((-time - s) * two_pi_over_p);
            }
            return 0.5 * (aa * std.math.pow(f32, 2.0, -10.0 * time) *
                          @sin((time - s) * two_pi_over_p)) + 1.0;
        },
        else => {
            const time = factor;
            const aa = __elastic_actual_amplitude(amplitude, s, time);
            return aa * std.math.pow(f32, 2.0, -10.0 * time) *
                   @sin((time - s) * two_pi_over_p) + 1.0;
        },
    }
}
"""

# colorLerp (color.cpp): per-channel lround(clamp(a*(1-mix)+b*mix)) computed
# in float — a/b are uint8 channel values, mix the (possibly eased) fraction.
# The eased variants fold the interpolator transform into the same call
# because Koru rejects calls nested inside argument position; they need the
# EASE_KZ_HELPERS solver fns, so they emit only when a channel track uses
# that interpolator kind.
U8LERP_KZ_PROC = """\
fn __channel_lerp(a: f64, b: f64, mix: f64) f64 {
    const a32: f32 = @floatCast(a);
    const b32: f32 = @floatCast(b);
    const m32: f32 = @floatCast(mix);
    const v = @max(0.0, @min(255.0, a32 * (1.0 - m32) + b32 * m32));
    return @as(f64, @floatCast(@round(v)));
}

~proc __u8lerp|zig {
    return __channel_lerp(a, b, mix);
}

"""

U8LERP_KZ_PROCS = {
    "CubicEaseInterpolator": """\
~proc __u8lerp-cubic|zig {
    const xf: f32 = @floatCast(f);
    const t = __bezier_t(xf, @floatCast(x1), @floatCast(x2));
    const y = __calc_bezier(t, @floatCast(y1), @floatCast(y2));
    return __channel_lerp(a, b, @as(f64, @floatCast(y)));
}

""",
    "ElasticInterpolator": """\
~proc __u8lerp-elastic|zig {
    const xf: f32 = @floatCast(f);
    const transform = __elastic_transform(xf, easing, @floatCast(amplitude), @floatCast(period));
    return __channel_lerp(a, b, @as(f64, @floatCast(transform)));
}

""",
}

EASE_KZ_PROCS = {
    "CubicEaseInterpolator": """\
~proc __ease-cubic-value|zig {
    const xf: f32 = @floatCast(f);
    const t = __bezier_t(xf, @floatCast(x1), @floatCast(x2));
    const y = __calc_bezier(t, @floatCast(y1), @floatCast(y2));
    const from32: f32 = @floatCast(from);
    const to32: f32 = @floatCast(to);
    return @as(f64, @floatCast(from32 + (to32 - from32) * y));
}
""",
    "ElasticInterpolator": """\
~proc __ease-elastic-value|zig {
    const xf: f32 = @floatCast(f);
    const transform = __elastic_transform(xf, easing, @floatCast(amplitude), @floatCast(period));
    const from32: f32 = @floatCast(from);
    const to32: f32 = @floatCast(to);
    return @as(f64, @floatCast(from32 + (to32 - from32) * transform));
}
""",
}


def generate_tracks(decoded, selections):
    lines = ["import std/proto", "import std/tracker", "import std/signal", "",
             "std/proto(Transform) {"]
    lines.extend(f"    {field}: f64" for field in TRANSFORM_FIELDS)
    lines.append("}")
    exports = {}
    used_kinds = set()
    used_channel_kinds = set()
    used_u8lerp = False
    for index, (board, animation, slot) in enumerate(selections):
        slot = int(slot)
        cols, pfields = tracks(decoded, board, animation, slot)
        if len({pfields[p] for p in cols}) != len(cols):
            raise ValueError(f"{board}/{animation}/slot {slot}: duplicate field names")
        prefix = f"{alias(board)}.timeline.{alias(animation)}.slot-{slot}"
        if prefix in exports:
            raise ValueError(f"alias collision: {exports[prefix]} and {(board, animation, slot)}")
        exports[prefix] = board, animation, slot
        track = f"pose-{index}"
        # A property stays a tracker column only while every segment is the
        # same interpolation with no keyed interpolator; anything else gets a
        # per-property evaluator so eased and mixed tracks stay exact.
        tracker_cols = {}
        eval_cols = {}
        for prop, keys in cols.items():
            segs = keys[:-1]
            uniform = all(k[2] == segs[0][2] and k[3] is None for k in segs) if segs else True
            whole_ms = all(float(k[0]).is_integer() for k in keys)
            # Tracker columns must name a Transform proto field; bone length
            # and any future non-transform property always take the evaluator.
            if uniform and whole_ms and pfields[prop] in TRANSFORM_FIELDS:
                tracker_cols[prop] = " linear" if (segs[0][2] if segs else keys[0][2]) else " step"
            else:
                eval_cols[prop] = keys
        if tracker_cols:
            lines += ["", f"// {board} / {animation} / slot {slot} in local milliseconds",
                      f"std/tracker({track}, on: Transform) {{"]
            header = ["ms"]
            for prop in tracker_cols:
                header.append(pfields[prop] + tracker_cols[prop])
            lines.append("    " + "    ".join(header))
            rows = {}
            for prop, keys in cols.items():
                if prop not in tracker_cols:
                    continue
                for ms, value, _, _ in keys:
                    rows.setdefault(int(ms), {})[prop] = str(value)
            for ms, row in sorted(rows.items()):
                lines.append(f"    {ms}    " + "    ".join(row.get(p, ".") for p in tracker_cols))
            lines.append("}")
            for prop in tracker_cols:
                field = pfields[prop]
                name = f"{prefix}.{alias(field)}"
                lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                          f"{name} = {track}-{field}(ms): keyed",
                          "    |> std/signal:sample(start: base, target: keyed, weight: mix): value -> value"]
        for prop, keys in eval_cols.items():
            field = pfields[prop]
            kind_set = used_channel_kinds if field == COLOR_TAG else used_kinds
            for _, _, _, interp in keys[:-1]:
                if interp is not None:
                    kind_set.add(interp[0])
            if field == COLOR_TAG:
                # KeyFrameColor: four channel evaluators over the packed-ARGB
                # keys. Channel order r,g,b,a matches the observer's output.
                channels = (("r", 16), ("g", 8), ("b", 0), ("a", 24))
                for cname, shift in channels:
                    ch_keys = [(ms, (v >> shift) & 0xFF, mode, interp)
                               for ms, v, mode, interp in keys]
                    ename = f"eval-{index}-{prop}-{cname}"
                    lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                              f"{ename} = {eval_body(ch_keys, channel=True)}"]
                    name = f"{prefix}.color-{cname}"
                    lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                              f"{name} = {ename}(ms: @as(f64, @floatFromInt(ms))): keyed",
                              "    |> __u8lerp(a: base, b: keyed, mix)"]
                used_u8lerp = True
                continue
            ename = f"eval-{index}-{prop}"
            lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                      f"{ename} = {eval_body(keys)}"]
            name = f"{prefix}.{alias(field)}"
            lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                      f"{name} = {ename}(ms: @as(f64, @floatFromInt(ms))): keyed",
                      "    |> std/signal:sample(start: base, target: keyed, weight: mix): value -> value"]
    ease_kz = ""
    if used_kinds or used_channel_kinds or used_u8lerp:
        decls = []
        if "CubicEaseInterpolator" in used_kinds:
            decls.append("tor __ease-cubic-value { f: f64, from: f64, to: f64, x1: f64, y1: f64, x2: f64, y2: f64 } -> f64")
        if "ElasticInterpolator" in used_kinds:
            decls.append("tor __ease-elastic-value { f: f64, from: f64, to: f64, easing: u64, amplitude: f64, period: f64 } -> f64")
        if used_u8lerp:
            decls.append("tor __u8lerp { a: f64, b: f64, mix: f64 } -> f64")
        if "CubicEaseInterpolator" in used_channel_kinds:
            decls.append("tor __u8lerp-cubic { a: f64, b: f64, f: f64, x1: f64, y1: f64, x2: f64, y2: f64 } -> f64")
        if "ElasticInterpolator" in used_channel_kinds:
            decls.append("tor __u8lerp-elastic { a: f64, b: f64, f: f64, easing: u64, amplitude: f64, period: f64 } -> f64")
        lines = decls + [""] + lines
        ease_kz = (EASE_KZ_HELPERS if used_kinds or used_channel_kinds else "") + \
            "".join(EASE_KZ_PROCS[k] for k in used_kinds) + \
            (U8LERP_KZ_PROC if used_u8lerp else "") + \
            "".join(U8LERP_KZ_PROCS[k] for k in used_channel_kinds)
    return "\n".join(lines) + "\n", ease_kz


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--track", nargs=3, action="append", metavar=("BOARD", "ANIMATION", "SLOT"),
                        help="select local transform columns instead of routers (repeatable)")
    args = parser.parse_args()
    try:
        decoded = decode(args.asset)
        if args.track:
            source, ease = generate_tracks(decoded, args.track)
            print(source, end="")
            if ease:
                # The easing math is a .kz companion of the module the caller
                # saves this source as; write it under a suggested name.
                out = args.asset.with_suffix(".ease.kz")
                out.write_text(ease)
                print(f"# easing companion written to {out} — rename to match "
                      f"the .k module basename", file=sys.stderr)
        else:
            print(generate(decoded), end="")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{args.asset}: {error}\n")
