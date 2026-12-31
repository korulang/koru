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

# Remaining corpus scalar pairs (VM/state-machine census leg): parametric
# shapes, constraints, text modifiers, layout/grid, viewmodel-instance
# numbers and scroll/dash/path helpers. Accessor names verified against
# the declaring generated *_base.hpp — often an ancestor base, so the
# observer casts once per property key (ParametricPathBase width/height
# covers Rectangle/Triangle/Ellipse; ConstraintBase strength covers all
# four constraint kinds; NestedLinearAnimationBase mix covers
# NestedRemapAnimation and NestedSimpleAnimation).
TARGET_FIELDS["Artboard"] = {**NODE_FIELDS, 7: "width", 8: "height"}
TARGET_FIELDS["Shape"] = {**NODE_FIELDS, 9: "xArtboard"}
TARGET_FIELDS["Ellipse"] = {**NODE_FIELDS, 20: "width", 21: "height"}
TARGET_FIELDS["Text"] = {**NODE_FIELDS, 371: "paragraphSpacing"}
TARGET_FIELDS.update({
    "Star": {127: "innerRadius"},
    "Rectangle": {20: "width", 21: "height"},
    "Triangle": {20: "width"},
    "TranslationConstraint": {172: "strength"},
    "RotationConstraint": {172: "strength"},
    "ScaleConstraint": {172: "strength"},
    "IKConstraint": {172: "strength"},
    "TextModifierGroup": {322: "x", 323: "y", 330: "scaleX", 331: "scaleY"},
    "TextModifierRange": {317: "falloffFrom", 319: "offset",
                          327: "modifyFrom"},
    "GridTrack": {1063: "trackValue"},
    "ViewModelInstanceNumber": {575: "propertyValue"},
    "NestedSimpleAnimation": {199: "speed", 200: "mix"},
    "LayoutComponentStyle": {498: "gapHorizontal", 499: "gapVertical",
                             508: "marginLeft", 512: "paddingLeft",
                             513: "paddingRight", 514: "paddingTop",
                             515: "paddingBottom", 517: "positionRight"},
    "ScrollConstraint": {762: "scrollPercentY", 763: "scrollIndex"},
    "DashPath": {690: "offset"},
    "TextStyleAxis": {288: "axisValue"},
    "ArtboardComponentListOverride": {859: "instanceWidth",
                                      860: "instanceHeight"},
    "ListFollowPathConstraint": {363: "distance", 888: "distanceEnd",
                                 889: "distanceOffset"},
    "ComponentOrigin": {1040: "originX"},
    "TextStylePaint": {274: "fontSize", 370: "lineHeight",
                       390: "letterSpacing"},
    "CustomPropertyNumber": {243: "propertyValue"},
    "ScriptInputNumber": {243: "propertyValue"},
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

# Discrete keyframe kinds (KeyFrameId/Uint/Bool/String). Their apply()
# ignores mix entirely — the selected frame's value lands whole, so each
# emits a step evaluator, not a blend. "uint" holds unless the property
# key is one of CoreRegistry::isInterpolatableUint's (additiveAmount and
# the ColorChannels rgba keys), which tween+round like a double. Accessor
# names verified against the generated *_base.hpp headers.
DISCRETE_FIELDS = {
    "Solo": {296: ("id", "active-component-id")},
    "DrawRules": {121: ("id", "draw-target-id")},
    "TextValueRun": {272: ("id", "style-id"), 268: ("string", "text")},
    "CustomPropertyEnum": {872: ("id", "property-value")},
    "TextStylePaint": {279: ("id", "font-asset-id")},
    "LayoutComponentStyle": {
        596: ("uint", "display"), 598: ("uint", "flex-direction"),
        599: ("uint", "direction"), 604: ("uint", "flex-wrap"),
        # intrinsicallySizedValue is bool-typed but corpus files drive it
        # with both KeyFrameBool and KeyFrameUint; either resolves through
        # setUint/setBool to the same stored bool.
        606: (("bool", "uint"), "intrinsically-sized"),
        632: ("uint", "layout-alignment"),
        655: ("uint", "layout-width-scale"),
        656: ("uint", "layout-height-scale")},
    "Text": {1027: ("uint", "vertical-trim-top"),
             1028: ("uint", "vertical-trim-bottom")},
    "Shape": {450: ("uint", "additive-amount")},
    "GridItemPlacement": {1049: ("uint", "grid-column-span"),
                          1050: ("uint", "grid-row-span")},
    "NestedSimpleAnimation": {201: ("bool", "is-playing")},
    "NestedBool": {238: ("bool", "nested-value")},
    "Feather": {752: ("bool", "inner")},
    "ClippingShape": {94: ("bool", "is-visible")},
    "NestedArtboard": {895: ("bool", "is-paused")},
    "NestedArtboardLayout": {895: ("bool", "is-paused")},
    "LayoutComponent": {196: ("bool", "clip")},
    "CustomPropertyBoolean": {245: ("bool", "property-value")},
    "ViewModelInstanceBoolean": {593: ("bool", "property-value")},
    "ScrollConstraint": {891: ("bool", "interactive")},
    "FollowPathConstraint": {364: ("bool", "orient")},
    "CustomPropertyString": {246: ("string", "property-value")},
}

# KeyFrameCallback carries no value — CoreRegistry::isCallback props are
# skipped by KeyedObject::apply and instead fire through
# reportKeyedCallbacks when playback crosses a key time. The prop keys
# are the generated .triggerPropertyKey/.firePropertyKey constants.
CALLBACK_FIELDS = {
    "Event": {395: ("callback", "trigger")},
    "AudioEvent": {395: ("callback", "trigger")},
    "ViewModelInstanceTrigger": {1016: ("callback", "fire")},
    "CustomPropertyTrigger": {869: ("callback", "fire")},
    "NestedTrigger": {401: ("callback", "fire")},
}

# CoreRegistry::isInterpolatableUint — the only uint property keys that
# tween instead of holding (keyframe_uint.cpp).
INTERP_UINT_KEYS = {450, 452, 118, 136, 210, 218}

# Uint-keyed props whose storage is a bool — the registry's setUint/getUint
# collapses any nonzero value to 1, so the evaluator emits 0/1.
BOOL_BACKED_UINT = {606}

# Frame kind -> (value property key, wire default). KeyFrameCallback has
# no value key; its only field is the frame time (prop 67).
FRAME_VALUE_KEYS = {
    "KeyFrameDouble": (70, 0),
    "KeyFrameColor": (88, 0),
    "KeyFrameId": (122, 0xFFFFFFFF),
    "KeyFrameUint": (631, 0),
    "KeyFrameBool": (181, False),
    "KeyFrameString": (280, ""),
}
FRAME_KIND_TAG = {
    "KeyFrameDouble": "double", "KeyFrameColor": "color",
    "KeyFrameId": "id", "KeyFrameUint": "uint",
    "KeyFrameBool": "bool", "KeyFrameString": "string",
    "KeyFrameCallback": "callback",
}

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


# startSeconds() (linear_animation.cpp): workStart/fps when the work area
# is enabled, else 0 — the isAtStartFrame reference for callback offsets.
def animation_start_ms(decoded, board, animation):
    objects = decoded["objects"]

    def select(kind, key, name, indices):
        ids = [i for i in indices if objects[i]["type_name"] == kind
               and fields(objects[i]).get(key) == name]
        if len(ids) != 1:
            raise ValueError(f"{kind} {name!r}: expected one match, found {ids}")
        return ids[0]

    def locate(kind, index, indices):
        ids = [i for i in indices if objects[i]["type_name"] == kind]
        if not 0 <= index < len(ids):
            raise ValueError(f"{kind} index {index} out of range")
        return ids[index]

    span = range(len(objects))
    art = locate("Artboard", board, span) if isinstance(board, int) \
        else select("Artboard", 4, board, span)
    limit = next((i for i in range(art + 1, len(objects))
                  if objects[i]["type_name"] == "Artboard"), len(objects))
    anim = locate("LinearAnimation", animation, range(art + 1, limit)) \
        if isinstance(animation, int) \
        else select("LinearAnimation", 55, animation, range(art + 1, limit))
    meta = fields(objects[anim])
    fps = meta.get(56, 60)
    start = meta.get(60, 0) if meta.get(62) else 0
    return start * 1000.0 / fps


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

    def locate(kind, index, indices):
        ids = [i for i in indices if objects[i]["type_name"] == kind]
        if not 0 <= index < len(ids):
            raise ValueError(f"{kind} index {index} out of range")
        return ids[index]

    span = range(len(objects))
    art = locate("Artboard", board, span) if isinstance(board, int) \
        else select("Artboard", 4, board, span)
    limit = end(art, {"Artboard"}, len(objects))
    anim = locate("LinearAnimation", animation, range(art+1, limit)) \
        if isinstance(animation, int) \
        else select("LinearAnimation", 55, animation, range(art+1, limit))
    meta = fields(objects[anim])
    fps = meta.get(56, 60)
    if not fps or meta.get(376) or meta.keys() - {55, 56, 57, 58, 59, 60, 61, 62, 376}:
        raise ValueError(f"object {anim}: unsupported animation settings {meta}")
    targets = [o for o in objects[art:anim] if o["slot"] == slot]
    target_type = targets[0]["type_name"] if len(targets) == 1 else None
    prop_fields = {}
    for table in (TARGET_FIELDS, COLOR_FIELDS, DISCRETE_FIELDS, CALLBACK_FIELDS):
        for p, spec in (table.get(target_type) or {}).items():
            if p in prop_fields:
                raise ValueError(f"{target_type} prop {p}: duplicate field spec")
            if table is TARGET_FIELDS:
                spec = ("double", spec)
            elif table is COLOR_FIELDS:
                spec = ("color", spec)
            prop_fields[p] = spec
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
    frame_kinds = {}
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
        elif kind == "DataBindContext":
            # Per-keyframe viewmodel binding metadata (sourcePathIds
            # bytes). It overrides the authored value only when a bound
            # instance resolves at runtime; the authored key still
            # decodes, so the track keeps its fallback semantics.
            continue
        elif kind in FRAME_KIND_TAG and prop is not None:
            tag = FRAME_KIND_TAG[kind]
            expected = prop_fields[prop]
            allowed = expected[0] if isinstance(expected[0], tuple) else (expected[0],)
            if tag not in allowed:
                raise ValueError(f"object {i}: {kind} cannot drive prop {prop} ({expected[1]})")
            if prop in frame_kinds and frame_kinds[prop] != tag:
                raise ValueError(f"object {i}: mixed keyframe kinds on prop {prop}")
            frame_kinds[prop] = tag
            frame = f.get(67, 0)
            # Key times are exact in seconds (frame / fps); emit them as
            # fractional milliseconds so 60 fps assets keep their real
            # boundaries. Evaluators take f64 ms; tracker columns still
            # require whole milliseconds (see generate_tracks).
            ms = frame * 1000.0 / fps
            if kind == "KeyFrameCallback":
                # Plain KeyFrame: only the frame time, no value/interp.
                if f.keys() - {67}:
                    raise ValueError(f"object {i}: unsupported keyframe {f}")
                value, mode, interp = None, 0, None
            else:
                value_key, default = FRAME_VALUE_KEYS[kind]
                mode = f.get(68, 0)
                value = f.get(value_key, default)
                allowed = {67, 68, 69, value_key}
                valid = (mode in SEGMENT_MODES and not f.keys() - allowed)
                if kind == "KeyFrameDouble":
                    valid = valid and math.isfinite(value)
                elif kind == "KeyFrameColor":
                    valid = valid and isinstance(value, int) \
                        and 0 <= value <= 0xFFFFFFFF
                elif kind == "KeyFrameId":
                    valid = valid and isinstance(value, int) \
                        and 0 <= value <= 0xFFFFFFFF
                elif kind == "KeyFrameUint":
                    valid = valid and isinstance(value, int) \
                        and 0 <= value <= 0xFFFFFFFF
                elif kind == "KeyFrameBool":
                    valid = valid and isinstance(value, bool)
                elif kind == "KeyFrameString":
                    valid = valid and isinstance(value, str)
                if not valid:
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
    return columns, {p: (frame_kinds[p], prop_fields[p][1]) for p in columns}


def fnum(value):
    text = format(value, ".17g")
    return text if any(c in text for c in ".eE") else text + ".0"


def segment_expr(left, right, channel=False, uint=False):
    """Value expression for the open interval (left.ms, right.ms)."""
    t0, value, mode, interp = left
    if mode == 0:
        return fnum(value)
    if uint:
        # Interpolatable uint (keyframe_uint.cpp): the eased/linear float
        # result is roundToUint'd inside the proc — f32 math end to end.
        seg = "__uint-seg-linear"
        args = f"t: ms, t0: {fnum(t0)}, t1: {fnum(right[0])}, " \
               f"from: {fnum(value)}, to: {fnum(right[1])}"
        if interp is not None:
            kind = interp[0]
            if kind == "CubicEaseInterpolator":
                _, x1, y1, x2, y2 = interp
                seg = "__uint-seg-cubic"
                args += f", x1: {fnum(x1)}, y1: {fnum(y1)}, " \
                        f"x2: {fnum(x2)}, y2: {fnum(y2)}"
            elif kind == "ElasticInterpolator":
                _, easing, amplitude, period = interp
                seg = "__uint-seg-elastic"
                args += f", easing: {int(easing)}, " \
                        f"amplitude: {fnum(amplitude)}, period: {fnum(period)}"
            else:
                raise ValueError(f"unhandled interpolator {kind}")
        return f"{seg}({args})"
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


def eval_body(keys, channel=False, uint=False):
    """Nested-if evaluator matching KeyedProperty::apply: a key's own value
    lands on its exact millisecond; easing only runs strictly inside a
    segment, so elastic curves that do not start at zero stay honest.
    channel=True wraps interpolated segments in __u8lerp — the per-channel
    uint8 lerp+round colorLerp performs (hold/exact keys stay raw ints).
    uint=True emits __uint-seg-* procs that roundToUint the interpolated
    float inside f32 math (keyframe_uint.cpp applyInterpolation)."""
    decisions = [(f"ms <= {fnum(keys[0][0])}", fnum(keys[0][1]))]
    for i in range(len(keys) - 1):
        decisions.append((f"ms < {fnum(keys[i + 1][0])}",
                          segment_expr(keys[i], keys[i + 1], channel, uint)))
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


# KeyFrameCallback fires through KeyedProperty::reportKeyedCallbacks, not
# apply(): playback crossing (from,to) reports every key whose index lands
# in the offset-adjusted range. The emitted tors reproduce that math as a
# nested-if over the from/to regions — leaf values are literals computed
# here with the same closestFrameIndex port.
def _region_order(region, count):
    kind, j = region
    if kind == "pre":
        return 0
    if kind == "post":
        return 2 * count
    return 2 * j + (1 if kind == "exact" else 0)


def _region_index(region, off, count):
    kind, j = region
    if kind == "pre":
        return 0
    if kind == "post":
        return count
    if kind == "open":
        return j
    return j + off


def _fires_partition(var, times):
    conds = [(f"{var} < {fnum(times[0])}", ("pre", 0))]
    conds.append((f"{var} <= {fnum(times[0])}", ("exact", 0)))
    for j in range(1, len(times)):
        conds.append((f"{var} < {fnum(times[j])}", ("open", j)))
        conds.append((f"{var} <= {fnum(times[j])}", ("exact", j)))
    return conds


def _fires_leaf(from_region, to_region, is_at_start, times):
    """(count, delta-sum-expr) for one region pair — a port of
    reportKeyedCallbacks' index math. Delta sums stay symbolic in `to_ms`
    because each fire reports secondsTo - frame->seconds()."""
    if from_region == to_region:
        return "0.0", "0.0"
    count = len(times)
    forward = _region_order(from_region, count) < _region_order(to_region, count)
    if forward:
        from_off = 0 if is_at_start else 1
        to_off = 1
    else:
        from_off = 1 if is_at_start else 0
        to_off = 0
    i_from = _region_index(from_region, from_off, count)
    i_to = _region_index(to_region, to_off, count)
    lo, hi = sorted((i_from, i_to))
    fired = times[lo:hi]
    total = hi - lo
    if total == 0:
        return "0.0", "0.0"
    return fnum(total), f"{fnum(total)} * to_ms - {fnum(sum(fired))}"


def _if_tree(conds, leaf, depth=0):
    """Render partition(cond)->region decisions as a nested if-expression.
    leaf(region) returns an expression string (may itself be multiline)."""
    pad = " " * (depth + 4)
    if not conds:
        return leaf(("post", 0), depth + 4)
    cond, region = conds[0]
    if len(conds) == 1:
        return (f"if({cond})\n{pad}| then -> {leaf(region, depth + 4)}\n"
                f"{pad}| else -> {leaf(('post', 0), depth + 4)}")
    child = _if_tree(conds[1:], leaf, depth + 4)
    cl = child.split("\n")
    return (f"if({cond})\n{pad}| then -> {leaf(region, depth + 4)}\n"
            f"{pad}| else -> {cl[0]}\n" + "\n".join(cl[1:]))


def fires_bodies(times, start_ms):
    """Two Koru expressions over params from_ms/to_ms: fire count and the
    summed (to_ms - key_ms) deltas, matching reportKeyedCallbacks for a
    forward playthrough (speedDirection 1, fromPong false)."""
    fconds = _fires_partition("from_ms", times)
    tconds = _fires_partition("to_ms", times)
    # isAtStartFrame = (startTime == secondsFrom): only the from-region
    # containing start_ms needs the extra equality split.
    def contains(region):
        kind, j = region
        if kind == "pre":
            return start_ms < times[0]
        if kind == "post":
            return start_ms > times[-1]
        if kind == "exact":
            return start_ms == times[j]
        lo = times[j - 1] if j > 0 else -math.inf
        return lo < start_ms < times[j]
    candidates = [r for _, r in fconds] + [("post", 0)]
    start_region = next((r for r in candidates if contains(r)), None)

    exprs = []
    for pick in (0, 1):
        def to_tree(from_region, is_at_start, depth):
            return _if_tree(tconds, lambda rt, d, fr=from_region, sa=is_at_start:
                            _fires_leaf(fr, rt, sa, times)[pick], depth)

        def from_leaf(from_region, depth):
            if from_region == start_region:
                s = fnum(start_ms)
                pad = " " * (depth + 4)
                return (f"if(from_ms == {s})\n{pad}| then -> {to_tree(from_region, True, depth + 4)}\n"
                        f"{pad}| else -> {to_tree(from_region, False, depth + 4)}")
            return to_tree(from_region, False, depth)

        exprs.append(_if_tree(fconds, from_leaf))
    return exprs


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

# roundToUint (keyframe_uint.cpp): f32 in, negatives clamp to 0, else
# lround — half away from zero, same as Zig @round.
UINT_KZ_HELPER = """\
fn __uround(v: f64) f64 {
    const v32: f32 = @floatCast(v);
    if (v32 <= 0.0) return 0.0;
    return @as(f64, @floatCast(@round(v32)));
}
"""

# __uint-seg-*: KeyFrameUint::applyInterpolation for interpolatable props —
# frameValue = from + (to - from) * f (or the interpolator's transformValue)
# computed in f32, then roundToUint. Times arrive in ms and convert to the
# float seconds KeyFrame::seconds() stores.
UINT_KZ_PROCS = {
    None: """\
~proc __uint-seg-linear|zig {
    const s: f32 = @as(f32, @floatCast(t)) / 1000.0;
    const a: f32 = @as(f32, @floatCast(t0)) / 1000.0;
    const b: f32 = @as(f32, @floatCast(t1)) / 1000.0;
    const f = (s - a) / (b - a);
    const from32: f32 = @floatCast(from);
    const to32: f32 = @floatCast(to);
    return __uround(@as(f64, @floatCast(from32 + (to32 - from32) * f)));
}
""",
    "CubicEaseInterpolator": """\
~proc __uint-seg-cubic|zig {
    const s: f32 = @as(f32, @floatCast(t)) / 1000.0;
    const a: f32 = @as(f32, @floatCast(t0)) / 1000.0;
    const b: f32 = @as(f32, @floatCast(t1)) / 1000.0;
    const f = (s - a) / (b - a);
    const tt = __bezier_t(f, @floatCast(x1), @floatCast(x2));
    const y = __calc_bezier(tt, @floatCast(y1), @floatCast(y2));
    const from32: f32 = @floatCast(from);
    const to32: f32 = @floatCast(to);
    return __uround(@as(f64, @floatCast(from32 + (to32 - from32) * y)));
}
""",
    "ElasticInterpolator": """\
~proc __uint-seg-elastic|zig {
    const s: f32 = @as(f32, @floatCast(t)) / 1000.0;
    const a: f32 = @as(f32, @floatCast(t0)) / 1000.0;
    const b: f32 = @as(f32, @floatCast(t1)) / 1000.0;
    const f = (s - a) / (b - a);
    const transform = __elastic_transform(f, easing, @floatCast(amplitude), @floatCast(period));
    const from32: f32 = @floatCast(from);
    const to32: f32 = @floatCast(to);
    return __uround(@as(f64, @floatCast(from32 + (to32 - from32) * transform)));
}
""",
}

# applyUint's outer blend: roundToUint(getUint * (1-mix) + value * mix),
# all f32. Params b/k/m dodge the base/keyed/mix names so call sites can
# label without PARSE005's redundant-label refusal.
UINTMIX_KZ_PROC = """\
~proc __uintmix|zig {
    const b32: f32 = @floatCast(b);
    const k32: f32 = @floatCast(k);
    const m32: f32 = @floatCast(m);
    return __uround(@as(f64, @floatCast(b32 * (1.0 - m32) + k32 * m32)));
}
"""


def generate_tracks(decoded, selections):
    lines = ["import std/proto", "import std/tracker", "import std/signal", "",
             "std/proto(Transform) {"]
    lines.extend(f"    {field}: f64" for field in TRANSFORM_FIELDS)
    lines.append("}")
    exports = {}
    used_kinds = set()
    used_channel_kinds = set()
    used_u8lerp = False
    used_uint_kinds = set()
    used_uintmix = False
    used_fires = False
    for index, (board, animation, slot) in enumerate(selections):
        slot = int(slot)
        cols, pfields = tracks(decoded, board, animation, slot)
        if len({pfields[p][1] for p in cols}) != len(cols):
            raise ValueError(f"{board}/{animation}/slot {slot}: duplicate field names")
        bpart = f"artboard-{board}" if isinstance(board, int) else alias(board)
        apart = f"animation-{animation}" if isinstance(animation, int) \
            else alias(animation)
        prefix = f"{bpart}.timeline.{apart}.slot-{slot}"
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
            kind = pfields[prop][0]
            if kind == "callback":
                eval_cols[prop] = keys
                continue
            segs = keys[:-1]
            uniform = all(k[2] == segs[0][2] and k[3] is None for k in segs) if segs else True
            whole_ms = all(float(k[0]).is_integer() for k in keys)
            # Tracker columns must name a Transform proto field; bone length
            # and any future non-transform property always take the evaluator.
            if kind == "double" and uniform and whole_ms \
                    and pfields[prop][1] in TRANSFORM_FIELDS:
                tracker_cols[prop] = " linear" if (segs[0][2] if segs else keys[0][2]) else " step"
            else:
                eval_cols[prop] = keys
        if tracker_cols:
            lines += ["", f"// {board} / {animation} / slot {slot} in local milliseconds",
                      f"std/tracker({track}, on: Transform) {{"]
            header = ["ms"]
            for prop in tracker_cols:
                header.append(pfields[prop][1] + tracker_cols[prop])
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
                field = pfields[prop][1]
                name = f"{prefix}.{alias(field)}"
                lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                          f"{name} = {track}-{field}(ms): keyed",
                          "    |> std/signal:sample(start: base, target: keyed, weight: mix): value -> value"]
        for prop, keys in eval_cols.items():
            kind, field = pfields[prop]
            name = f"{prefix}.{alias(field)}"
            if kind == "callback":
                # Fire schedule, not a property write: two tors reproduce
                # reportKeyedCallbacks' count and summed deltas per interval.
                if len(keys) > 8:
                    raise ValueError(f"{board}/{animation}/slot {slot} prop {prop}: "
                                     f"{len(keys)} callback keys exceed the fires-tree budget")
                times = [k[0] for k in keys]
                start_ms = animation_start_ms(decoded, board, animation)
                count_body, delta_body = fires_bodies(times, start_ms)
                used_fires = True
                for suffix, body in (("fires", count_body), ("deltas", delta_body)):
                    lines += ["", f"pub tor {name}-{suffix} {{ from_ms: f64, to_ms: f64 }} -> f64",
                              f"{name}-{suffix} = {body}"]
                continue
            if kind == "color":
                for _, _, _, interp in keys[:-1]:
                    if interp is not None:
                        used_channel_kinds.add(interp[0])
                # KeyFrameColor: four channel evaluators over the packed-ARGB
                # keys. Channel order r,g,b,a matches the observer's output.
                channels = (("r", 16), ("g", 8), ("b", 0), ("a", 24))
                for cname, shift in channels:
                    ch_keys = [(ms, (v >> shift) & 0xFF, mode, interp)
                               for ms, v, mode, interp in keys]
                    ename = f"eval-{index}-{prop}-{cname}"
                    lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                              f"{ename} = {eval_body(ch_keys, channel=True)}"]
                    cname_tor = f"{prefix}.color-{cname}"
                    lines += ["", f"pub tor {cname_tor} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                              f"{cname_tor} = {ename}(ms: @as(f64, @floatFromInt(ms))): keyed",
                              "    |> __u8lerp(a: base, b: keyed, mix)"]
                used_u8lerp = True
                continue
            ename = f"eval-{index}-{prop}"
            if kind in ("bool", "id", "uint", "string") \
                    and not (kind == "uint" and prop in INTERP_UINT_KEYS):
                # Discrete kinds hold the selected frame's value whole —
                # apply() ignores mix. String values emit as table indices;
                # check.py maps them back through the asset's decode.
                if kind == "string":
                    strings = list(dict.fromkeys(v for _, v, _, _ in keys))
                    index_of = {v: i for i, v in enumerate(strings)}
                    step_keys = [(ms, float(index_of[v]), 0, None)
                                 for ms, v, _, _ in keys]
                elif kind == "bool":
                    step_keys = [(ms, 1 if v else 0, 0, None)
                                 for ms, v, _, _ in keys]
                elif kind == "uint" and prop in BOOL_BACKED_UINT:
                    # intrinsicallySizedValue stores a bool; setUint/getUint
                    # round-trip through it as 0/1 (CoreRegistry).
                    step_keys = [(ms, 1 if v else 0, 0, None)
                                 for ms, v, _, _ in keys]
                else:
                    step_keys = [(ms, v, 0, None) for ms, v, _, _ in keys]
                lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                          f"{ename} = {eval_body(step_keys)}"]
                lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                          f"{name} = {ename}(ms: @as(f64, @floatFromInt(ms)))"]
                continue
            if kind == "uint":
                # Interpolatable uint: rounded keyed value, then applyUint's
                # own roundToUint blend against the live property.
                for _, _, _, interp in keys[:-1]:
                    if interp is not None:
                        used_uint_kinds.add(interp[0])
                lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                          f"{ename} = {eval_body(keys, uint=True)}"]
                lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                          f"{name} = {ename}(ms: @as(f64, @floatFromInt(ms))): keyed",
                          "    |> __uintmix(b: base, k: keyed, m: mix)"]
                used_uintmix = True
                continue
            for _, _, _, interp in keys[:-1]:
                if interp is not None:
                    used_kinds.add(interp[0])
            lines += ["", f"tor {ename} {{ ms: f64 }} -> f64",
                      f"{ename} = {eval_body(keys)}"]
            lines += ["", f"pub tor {name} {{ ms: u64, base: f64, mix: f64 }} -> f64",
                      f"{name} = {ename}(ms: @as(f64, @floatFromInt(ms))): keyed",
                      "    |> std/signal:sample(start: base, target: keyed, weight: mix): value -> value"]
    ease_kz = ""
    if used_kinds or used_channel_kinds or used_u8lerp or used_uint_kinds or used_uintmix:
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
        if used_uint_kinds or used_uintmix:
            decls.append("tor __uint-seg-linear { t: f64, t0: f64, t1: f64, from: f64, to: f64 } -> f64")
            if "CubicEaseInterpolator" in used_uint_kinds:
                decls.append("tor __uint-seg-cubic { t: f64, t0: f64, t1: f64, from: f64, to: f64, x1: f64, y1: f64, x2: f64, y2: f64 } -> f64")
            if "ElasticInterpolator" in used_uint_kinds:
                decls.append("tor __uint-seg-elastic { t: f64, t0: f64, t1: f64, from: f64, to: f64, easing: u64, amplitude: f64, period: f64 } -> f64")
        if used_uintmix:
            decls.append("tor __uintmix { b: f64, k: f64, m: f64 } -> f64")
        lines = decls + [""] + lines
        ease_kz = (EASE_KZ_HELPERS if used_kinds or used_channel_kinds
                   or "CubicEaseInterpolator" in used_uint_kinds
                   or "ElasticInterpolator" in used_uint_kinds else "") + \
            "".join(EASE_KZ_PROCS[k] for k in used_kinds) + \
            (U8LERP_KZ_PROC if used_u8lerp else "") + \
            "".join(U8LERP_KZ_PROCS[k] for k in used_channel_kinds) + \
            (UINT_KZ_HELPER if used_uintmix else "") + \
            (UINT_KZ_PROCS[None] if used_uintmix else "") + \
            "".join(UINT_KZ_PROCS[k] for k in used_uint_kinds) + \
            (UINTMIX_KZ_PROC if used_uintmix else "")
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
