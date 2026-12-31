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

from import_riv import ROOT, RIVE, decode, generate, generate_tracks, tracks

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


# The expected names and property IDs are independent of generator output.
TRACK_CASES = {
    "focus_bounds_moving_host": [
        ("Main", "Slide", 2, "main.timeline.slide.slot-2", {13: "x", 14: "y"})],
    "state_return_reuse": [
        ("Main", "Left", 1, "main.timeline.left.slot-1", {13: "x"})],
    "artboard_opacity_and_transform_test": [
        ("RotatedArtboard", "Timeline 1", 0, "rotated-artboard.timeline.timeline-1.slot-0",
         {18: "opacity"})],
    "component_based_conditions": [
        ("Artboard", "toBlue", 1, "artboard.timeline.to-blue.slot-1", {15: "rotation"}),
        ("Artboard", "toRed", 1, "artboard.timeline.to-red.slot-1", {17: "scale-y"}),
        ("Artboard", "toGreen", 1, "artboard.timeline.to-green.slot-1", {16: "scale-x"})],
    "joystick_flag_test": [
        ("New Artboard", "invert_y", 4, "new-artboard.timeline.invert-y.slot-4",
         {13: "x", 14: "y"})],
    # Eased tracks: prop 69 interpolators and fractional key times route to
    # per-property evaluators; the .kz sibling carries the zig easing math.
    "bankcard": [
        ("main", "Timeline 1", 26, "main.timeline.timeline-1.slot-26",
         {16: "scale-x", 17: "scale-y", 18: "opacity"})],
    "spotify_kids_demo": [
        ("Main Artboard", "Zoom On Cover", 126, "main-artboard.timeline.zoom-on-cover.slot-126",
         {13: "x", 14: "y", 15: "rotation", 16: "scale-x", 17: "scale-y", 18: "opacity"})],
    "rewards_demo": [
        ("Chest", "Open", 68, "chest.timeline.open.slot-68",
         {15: "rotation", 16: "scale-x", 17: "scale-y", 18: "opacity"}),
        ("Item", "Horizontal", 6, "item.timeline.horizontal.slot-6",
         {90: "x"}),
        # LayoutComponentStyle positionRight (517), TextModifierGroup
        # y/scale (323/330/331).
        ("Chest", "Coin", 33, "chest.timeline.coin.slot-33",
         {517: "position-right"}),
        ("Button", "State_2", 42, "button.timeline.state-2.slot-42",
         {323: "y", 330: "scale-x", 331: "scale-y"})],
    "hunter_x_demo": [
        ("Animation", "Idle", 2061, "animation.timeline.idle.slot-2061",
         {13: "x", 14: "y", 17: "scale-y"}),
        # VM/state-machine census: artboard size, layout style paddings.
        ("Main Menu", "Timeline 2", 0, "main-menu.timeline.timeline-2.slot-0",
         {7: "width", 8: "height"}),
        ("Main Menu", "Timeline 1", 2, "main-menu.timeline.timeline-1.slot-2",
         {498: "gap-horizontal", 512: "padding-left", 513: "padding-right"}),
        ("Main Menu", "Timeline 2", 2, "main-menu.timeline.timeline-2.slot-2",
         {514: "padding-top", 515: "padding-bottom"})],
    # Non-Node transform targets: Shape is a Node descendant (eased x),
    # Bones share transform props 15-18 plus length 89, RootBones add
    # stored x/y at 90/91 — all outside the Node type but inside the
    # transform-component property space.
    "test_elastic": [
        ("New Artboard", "Timeline 1", 1, "new-artboard.timeline.timeline-1.slot-1",
         {13: "x"})],
    "coin": [
        ("Coin", "Vertical", 16, "coin.timeline.vertical.slot-16",
         {17: "scale-y", 91: "y"})],
    "death_knight": [
        ("MC Main Artboard", "Idle", 1391, "mc-main-artboard.timeline.idle.slot-1391",
         {15: "rotation", 89: "length", 91: "y"}),
        ("MC Main Artboard", "Idle", 33, "mc-main-artboard.timeline.idle.slot-33",
         {15: "rotation", 89: "length"}),
        # NestedSimpleAnimation speed/mix (props 199/200).
        ("MC Main Artboard", "Attack", 1625,
         "mc-main-artboard.timeline.attack.slot-1625", {199: "speed", 200: "mix"})],
    "jellyfish_test": [
        ("Jellyfish", "Idle", 32, "jellyfish.timeline.idle.slot-32",
         {90: "x", 91: "y"}),
        ("Jellyfish", "Press", 53, "jellyfish.timeline.press.slot-53",
         {15: "rotation"})],
    # Scalar KeyFrameDouble targets beyond transform components: path
    # vertices (x/y/radius and cubic control params), trim paths, feather,
    # stroke, gradient geometry, layout, constraints and nested values.
    # The observer dispatches per property key through the generated base
    # accessors — the same path CoreRegistry uses for apply().
    "echo_show_demo": [
        ("Face", "Sleeping", 184, "face.timeline.sleeping.slot-184",
         {24: "x", 25: "y", 26: "radius"}),
        ("Face", "Eyebrows", 165, "face.timeline.eyebrows.slot-165",
         {24: "x", 25: "y", 84: "in-rotation", 85: "in-distance",
          86: "out-rotation", 87: "out-distance"}),
        ("Face", "Sleeping", 513, "face.timeline.sleeping.slot-513",
         {299: "x", 300: "y"}),
        ("Main_Artboard", "Thundering-Kids", 324,
         "main-artboard.timeline.thundering-kids.slot-324",
         {33: "start-y", 34: "end-x", 35: "end-y", 42: "start-x"}),
        ("Main_Artboard", "AI Idle", 27, "main-artboard.timeline.ai-idle.slot-27",
         {33: "start-y", 34: "end-x", 35: "end-y", 42: "start-x", 46: "opacity"}),
        ("weather Kids", "Moon", 309, "weather-kids.timeline.moon.slot-309",
         {239: "nested-value"}),
        ("Sun_Shadow", "Sunset", 5, "sun-shadow.timeline.sunset.slot-5",
         {750: "offset-x", 751: "offset-y"}),
        # KeyFrameColor: packed-ARGB tracks emit four channel evaluators
        # (color-r/g/b/a) over uint8 lerp+round semantics. List-valued
        # specs mark color props; the observer returns r g b a per line.
        ("Main_Artboard", "AI Idle", 28,
         "main-artboard.timeline.ai-idle.slot-28",
         {38: ["color-r", "color-g", "color-b", "color-a"], 39: "position"}),
        ("Main_Artboard", "AI_Loop", 46,
         "main-artboard.timeline.ai-loop.slot-46",
         {38: ["color-r", "color-g", "color-b", "color-a"], 39: "position"}),
        ("weather Kids", "Moon_Loop", 177,
         "weather-kids.timeline.moon-loop.slot-177",
         {37: ["color-r", "color-g", "color-b", "color-a"]}),
        ("ThunderboltKids", "Thunderbolt", 13,
         "thunderbolt-kids.timeline.thunderbolt.slot-13",
         {37: ["color-r", "color-g", "color-b", "color-a"]}),
        ("Sun_Pos", "Sunset", 21, "sun-pos.timeline.sunset.slot-21",
         {38: ["color-r", "color-g", "color-b", "color-a"], 39: "position"}),
        # TextModifierGroup x/y (props 322/323).
        ("Main_Artboard", "DefaultMode", 138,
         "main-artboard.timeline.default-mode.slot-138", {322: "x", 323: "y"})],
    "component_list_follow_path": [
        ("Main", "Timeline 1", 13, "main.timeline.timeline-1.slot-13",
         {82: "rotation", 83: "distance"})],
    "car_widgets_v01": [
        ("COMPASS", "SW", 193, "compass.timeline.sw.slot-193",
         {749: "strength", 750: "offset-x", 751: "offset-y"}),
        ("TIRE PRESSURE", "FR_Red_Loop", 2725,
         "tire-pressure.timeline.fr-red-loop.slot-2725", {47: "thickness"}),
        ("TIRE PRESSURE", "RL_Red", 1880, "tire-pressure.timeline.rl-red.slot-1880",
         {749: "strength"}),
        ("TIRE PRESSURE", "RL_Red", 1879,
         "tire-pressure.timeline.rl-red.slot-1879",
         {37: ["color-r", "color-g", "color-b", "color-a"]}),
        ("TIRE PRESSURE", "FL_Red", 2077,
         "tire-pressure.timeline.fl-red.slot-2077",
         {38: ["color-r", "color-g", "color-b", "color-a"], 39: "position"})],
    "computed_root_transform": [
        ("list-main", "Timeline 1", 5, "list-main.timeline.timeline-1.slot-5",
         {7: "width"}),
        ("list-main", "Timeline 1", 10, "list-main.timeline.timeline-1.slot-10",
         {8: "height"})],
        # LayoutComponentStyle gapVertical (499) stays table-covered but
        # out of TRACK_CASES: its setter routes into yoga via
        # markLayoutNodeDirty and headless apply has no layout context —
        # live rive-cpp segfaults inside applyBaseStyle (same class as the
        # ScrollConstraint 891 import assert).
    "follow_path_constraint": [
        ("Artboard", "Timeline 1", 11, "artboard.timeline.timeline-1.slot-11",
         {363: "distance"})],
    "bullet_man": [
        ("Bullet Man", "Wick_2", 119, "bullet-man.timeline.wick-2.slot-119",
         {114: "start", 115: "end"}),
        ("Bullet Man", "Helmet", 149, "bullet-man.timeline.helmet.slot-149",
         {202: "time"}),
        # Constraint strength (prop 172) on two constraint kinds.
        ("Bullet Man", "Helmet", 203, "bullet-man.timeline.helmet.slot-203",
         {172: "strength"}),
        ("Bullet Man", "Helmet", 204, "bullet-man.timeline.helmet.slot-204",
         {172: "strength"})],
    "data_converter_to_number": [
        ("main", "Timeline 1", 3, "main.timeline.timeline-1.slot-3",
         {836: ["color-r", "color-g", "color-b", "color-a"]})],
    "spotify_kids_app_icon": [
        ("artboard", "Blink", 16, "artboard.timeline.blink.slot-16",
         {37: ["color-r", "color-g", "color-b", "color-a"]})],
    "zombie_skins": [
        ("Head_animation", "Rot_1", 22, "head-animation.timeline.rot-1.slot-22",
         {37: ["color-r", "color-g", "color-b", "color-a"]})],
    "rocket": [
        ("New Artboard", "Press", 80, "new-artboard.timeline.press.slot-80",
         {37: ["color-r", "color-g", "color-b", "color-a"]})],
    # Data-bound keyframes: DataBindContext objects interleave the
    # keyframe stream; apply() still resolves the authored values.
    "data_bind_keyframes_test": [
        ("Artboard", "Timeline 1", 12, "artboard.timeline.timeline-1.slot-12",
         {13: "x"}),
        ("Child", "Timeline 1", 1, "child.timeline.timeline-1.slot-1",
         {37: ["color-r", "color-g", "color-b", "color-a"]})],
    # VM/state-machine census tail: parametric shapes, text modifiers and
    # styles, constraints, layout/grid, viewmodel-instance numbers, scroll
    # and dash/path helpers. Integer board selectors address artboards
    # whose names collide (files carry two artboards both named "Artboard").
    "artboard_list_overrides": [
        ("Main-Vertical", "Timeline 1", 7,
         "main-vertical.timeline.timeline-1.slot-7", {859: "instance-width"}),
        ("Main", "Timeline 1", 7, "main.timeline.timeline-1.slot-7",
         {860: "instance-height"})],
    "nested_artboard_origin_override_test": [
        ("Main", "Timeline 1", 3, "main.timeline.timeline-1.slot-3",
         {1040: "origin-x"})],
    "additive_blendmode_test": [
        ("Artboard 1", "Timeline 1", 11, "artboard-1.timeline.timeline-1.slot-11",
         {243: "property-value"})],
    "stacked_path_effects": [
        ("main", "Timeline 1", 14, "main.timeline.timeline-1.slot-14",
         {690: "offset"})],
    "custom_property_trigger": [
        ("Main", "Timeline 2", 2, "main.timeline.timeline-2.slot-2",
         {20: "width", 21: "height"})],
    "layout_animation_transition_test": [
        ("Artboard", "Timeline 3", 23, "artboard.timeline.timeline-3.slot-23",
         {1063: "track-value"})],
    "joel_v3": [
        ("Character", "Idle", 1266, "character.timeline.idle.slot-1266",
         {172: "strength"}),
        ("Death", "Death_motion", 480, "death.timeline.death-motion.slot-480",
         {172: "strength"}),
        ("Zing", "Timeline 1", 5, "zing.timeline.timeline-1.slot-5",
         {288: "axis-value"})],
    "game_menu_ad_police_files": [
        ("ListItem", "idle", 190, "list-item.timeline.idle.slot-190",
         {508: "margin-left"})],
    "component_list_follow_path_distance": [
        # Duplicate artboard names: index 0 selects the keyed span.
        (0, "Timeline 1", 13, "artboard-0.timeline.timeline-1.slot-13",
         {363: "distance", 888: "distance-end", 889: "distance-offset"})],
    "animation_reset_cases": [
        ("blend-states", "blend-2-0", 11, "blend-states.timeline.blend-2-0.slot-11",
         {20: "width", 21: "height"})],
    "group_effect": [
        ("main", "Timeline 1", 28, "main.timeline.timeline-1.slot-28",
         {243: "property-value"})],
    "component_list_child_origin": [
        (0, "Timeline 1", 7, "artboard-0.timeline.timeline-1.slot-7",
         {763: "scroll-index"})],
    "virtualize_blendmode": [
        ("main", "Timeline 1", 9, "main.timeline.timeline-1.slot-9",
         {762: "scroll-percent-y"})],
    "layer_writes": [
        ("Alias", "Alias", 1, "alias.timeline.alias.slot-1",
         {9: "x-artboard"})],
    "layoutstest_8-planets-grid": [
        ("Rover Anim 3", "Flashlight", 5, "rover-anim-3.timeline.flashlight.slot-5",
         {127: "inner-radius"})],
    "text_fit_test": [
        ("Main", "Timeline 1", 1, "main.timeline.timeline-1.slot-1",
         {371: "paragraph-spacing"}),
        ("Main", "Timeline 1", 18, "main.timeline.timeline-1.slot-18",
         {370: "line-height", 390: "letter-spacing"})],
    "text_feather_falloff": [
        ("Artboard", "Timeline 1", 20, "artboard.timeline.timeline-1.slot-20",
         {317: "falloff-from", 327: "modify-from"})],
    "text_opacity_modifier": [
        (0, "Timeline 1", 8, "artboard-0.timeline.timeline-1.slot-8",
         {319: "offset"})],
    "solos_collapse_tests": [
        ("test-9-animated-path", "Timeline 1", 8,
         "test-9-animated-path.timeline.timeline-1.slot-8", {20: "width"})],
    "component_stateful_vm_instance": [
        ("ParentArtboard", "Timeline 1", 9,
         "parent-artboard.timeline.timeline-1.slot-9", {575: "property-value"})],
    "bindable_artboard_nesty": [
        ("Artboard", "Timeline 1", 3, "artboard.timeline.timeline-1.slot-3",
         {274: "font-size"})],
}


def reject_track(decoded, selection, reason):
    try:
        generate_tracks(decoded, [selection])
    except ValueError as error:
        if reason in str(error):
            return
        raise
    raise ValueError(f"accepted unsupported track: {reason}")


def replay_samples(work, imports, calls, times):
    """Replay value-sample calls and return rows in (time, call) order.

    Zig's comptime branch quota caps one caller near ~500 chained
    handlers, so large case tables split into chunks and the per-chunk
    rows are interleaved back into the flat expected order.
    """
    chunks = []
    for start in range(0, len(calls), 150):
        sub = calls[start:start + 150]
        body = "\n".join(f"tor read-{i} {{ ms: u64 }}\nread-{i} = {call}"
                         for i, call in enumerate(sub))
        chain = "\n        |> ".join(f"read-{i}(ms: @as(u64, @intCast(n)))"
                                      for i in range(len(sub)))
        caller = "\n".join(imports) + "\n" + body + f"""
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> {chain}
    | err _ |> std/io:print.ln("invalid time")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")
"""
        got = router.replay(build(work, caller), times)
        equal(len(got), len(times) * len(sub), "sample count")
        chunks.append((len(sub), got))
    flat = []
    for step in range(len(times)):
        for width, got in chunks:
            flat.extend(got[step * width:(step + 1) * width])
    return flat


def check_tracks(work):
    observer = router.reference(work, Path(__file__).with_name("observe_tracks.cpp").resolve())
    imports = ["import std/io", "import std/string"]
    calls = []
    expected = []
    assets = RIVE / ASSET.parent
    times = [0, 125, 499, 500, 501, 999, 1000, 1100, 500, 0]
    blends = [(0.0, 1.0), (0.25, 0.5), (0.75, 0.5), (0.25, 0.0)]
    # KeyFrameColor reseeds carry packed ARGB (0xAARRGGBB) as a decimal
    # token; each channel tor then blends its own 0-255 slice.
    color_blends = [(0x11223344, 1.0), (0x80A0B0C0, 0.5),
                    (0xFF00FF00, 0.5), (0x33445566, 0.0)]
    channel_shift = {"color-r": 16, "color-g": 8, "color-b": 0, "color-a": 24}
    reject_track(decode(assets / "ball_test.riv"), ("Nested Artboard", "Bounce", 2),
                 "unsupported keyframe")
    # Insert an off-centre y key. X should interpolate through the empty cell.
    slide = "focus_bounds_moving_host"
    original = (assets / f"{slide}.riv").read_bytes()
    final_y = bytes.fromhex("1e 43 3c 44 01 46 00 00 20 43 00")
    equal(original.count(final_y), 1, "end of slide")
    edited = work / "sparse.riv"
    intermediate = bytes.fromhex("1e 43 1e 44 01 46 00 00 34 43 00")  # 180 at 500 ms
    edited.write_bytes(original.replace(final_y, intermediate + final_y))
    for stem, selections in {**TRACK_CASES, "sparse": TRACK_CASES[slide]}.items():
        asset = edited if stem == "sparse" else assets / f"{stem}.riv"
        decoded = decode(asset)
        source, ease = generate_tracks(decoded, [s[:3] for s in selections])
        equal(generate_tracks(decode(asset), [s[:3] for s in selections]), (source, ease), stem)
        if stem == "sparse":
            if "500    .    180" not in source:
                raise ValueError("missing sparse midpoint")
            # Fractional key times must survive as real boundaries, never be
            # rounded onto the integer grid.
            invalid = deepcopy(decoded)
            mid = next(o for o in invalid["objects"] if o["type_name"] == "KeyFrameDouble"
                       and any(p["value"].get("uint") == 30 for p in o["props"]))
            frame = next(p for p in mid["props"] if p["key"] == 67)
            frame["value"]["uint"] = 1
            fractional, _ = generate_tracks(invalid, [selections[0][:3]])
            if "16.666666666666668" not in fractional:
                raise ValueError("fractional key time was rounded")
        (work / f"{stem}.k").write_text(source)
        if ease:
            (work / f"{stem}.kz").write_text(ease)
        imports.append(f"import app/{stem}")
        for board, animation, slot, prefix, props in selections:
            for key, spec in props.items():
                fields = spec if isinstance(spec, list) else [spec]
                is_color = isinstance(spec, list)
                for base, mix in (color_blends if is_color else blends):
                    inputs = "".join(f"{key} {ms} {base} {mix}\n" for ms in times)
                    rows = subprocess.check_output([observer, asset, str(board), str(animation), str(slot)],
                                                   input=inputs, text=True).splitlines()
                    equal(len(rows), len(times), f"{prefix}.{spec}")
                    if is_color:
                        # One observer line carries r g b a; fan out to the
                        # four channel tors, each blending its own slice.
                        channels = [list(map(float, row.split())) for row in rows]
                        for ci, field in enumerate(fields):
                            name = f"app/{stem}:{prefix}.{field}"
                            expected.append((name, base, mix,
                                             [v[ci] for v in channels]))
                            chan_base = (base >> channel_shift[field]) & 0xFF
                            calls.append(f"{name}(ms, base: {float(chan_base)}, mix: {mix}): value\n"
                                         '    |> std/io:print.ln("{{ value:f }}")')
                    else:
                        name = f"app/{stem}:{prefix}.{spec}"
                        expected.append((name, base, mix, list(map(float, rows))))
                        calls.append(f"{name}(ms, base: {base}, mix: {mix}): value\n"
                                     '    |> std/io:print.ln("{{ value:f }}")')
    rows = replay_samples(work, imports, calls, times)
    equal(len(rows), len(times)*len(calls), "track sample count")
    worst = 0
    for i, line in enumerate(rows):
        step, col = divmod(i, len(calls))
        name, base, mix, values = expected[col]
        error = abs(float(line)-values[step])
        if not error <= reversal.LIMIT:
            raise ValueError((name, times[step], base, mix, line, values[step]))
        worst = max(worst, error)
    print(f"Matched {len(rows)} property samples across {len(TRACK_CASES)} assets and one edit, "
          f"max error {worst:.8f}", flush=True)


# Non-interpolated keyframe kinds. Same (board, animation, slot, prefix,
# {prop: tor-field}) shape as TRACK_CASES; the resolved frame kind decides
# the oracle path — id/uint/bool compare numerically, string compares
# through the asset's first-appearance index table, callback goes to
# check_callbacks.
DISCRETE_CASES = {
    "collapse_data_binds": [
        ("test-2", "Timeline 1", 1, "test-2.timeline.timeline-1.slot-1",
         {296: "active-component-id"}),
        ("test-1", "Timeline 1", 52, "test-1.timeline.timeline-1.slot-52",
         {596: "display"})],
    "bullet_man": [
        ("Bullet Man", "Cannon", 598, "bullet-man.timeline.cannon.slot-598",
         {121: "draw-target-id"})],
    "component_based_conditions": [
        ("Artboard2", "toGreen", 5, "artboard2.timeline.to-green.slot-5",
         {872: "property-value"}),
        ("Artboard2", "toRed", 4, "artboard2.timeline.to-red.slot-4",
         {246: "property-value"})],
    "text_style_keyed_font": [
        ("My Artboard", "swap", 2, "my-artboard.timeline.swap.slot-2",
         {279: "font-asset-id"})],
    "additive_blendmode_test": [
        ("Artboard 1", "Timeline 1", 4, "artboard-1.timeline.timeline-1.slot-4",
         {450: "additive-amount"})],
    "text_vertical_trim_test": [
        ("Main", "Timeline 1", 2, "main.timeline.timeline-1.slot-2",
         {1027: "vertical-trim-top", 1028: "vertical-trim-bottom"})],
    "animated_clipping": [
        ("main-layout", "Timeline 1", 5, "main-layout.timeline.timeline-1.slot-5",
         {196: "clip"}),
        ("main-nodes", "Timeline 1", 24, "main-nodes.timeline.timeline-1.slot-24",
         {94: "is-visible"})],
    "data_converter_to_number": [
        ("main", "Timeline 1", 2, "main.timeline.timeline-1.slot-2",
         {245: "property-value"})],
    "death_knight": [
        ("MC Main Artboard", "Idle", 1625, "mc-main-artboard.timeline.idle.slot-1625",
         {201: "is-playing"})],
    "data_bind_test_cmdq": [
        ("Test Observation", "Loop Value Changes", 13,
         "test-observation.timeline.loop-value-changes.slot-13",
         {268: "text"})],
    "follow_path_shapes": [
        ("New Artboard", "Timeline 1", 100, "new-artboard.timeline.timeline-1.slot-100",
         {364: "orient"})],
    # Long-tail pairs: every remaining table entry gets an oracle case.
    # data_bind_keyframes_test exercises tracks() through interleaved
    # DataBindContext objects — apply() resolves authored values, the
    # viewmodel binding is a separate runtime layer.
    "data_bind_keyframes_test": [
        ("Artboard", "Timeline 1", 6, "artboard.timeline.timeline-1.slot-6",
         {268: "text"})],
    "layout_grid_stack": [
        ("GridWithLayoutsSizeSpanChanging", "Timeline 1", 25,
         "grid-with-layouts-size-span-changing.timeline.timeline-1.slot-25",
         {1050: "grid-row-span"}),
        ("GridWithLayoutsSizeSpanChanging", "Timeline 1", 15,
         "grid-with-layouts-size-span-changing.timeline.timeline-1.slot-15",
         {1049: "grid-column-span"})],
    "layer_writes": [
        ("ScaleTypes", "Toggle", 3, "scale-types.timeline.toggle.slot-3",
         {655: "layout-width-scale"}),
        ("Direction", "Rtl", 3, "direction.timeline.rtl.slot-3",
         {599: "direction"}),
        ("ScaleTypes", "Flag", 3, "scale-types.timeline.flag.slot-3",
         {606: "intrinsically-sized"})],
    "superbowl": [
        ("Summary", "isRightSide", 62, "summary.timeline.is-right-side.slot-62",
         {598: "flex-direction"}),
        ("Summary", "isRightSide", 20, "summary.timeline.is-right-side.slot-20",
         {632: "layout-alignment"})],
    "rewards_demo": [
        ("Button", "State_2", 33, "button.timeline.state-2.slot-33",
         {656: "layout-height-scale"})],
    "layoutstest_8-planets-grid": [
        ("TestScroll", "Timeline 2", 37,
         "test-scroll.timeline.timeline-2.slot-37",
         {598: "flex-direction", 604: "flex-wrap", 655: "layout-width-scale"})],
    "bidirectional_binding_source": [
        ("avatar_artboard", "playing", 2,
         "avatar-artboard.timeline.playing.slot-2", {895: "is-paused"})],
    "paused_nested_artboard_opacity": [
        ("Main", "Timeline 2", 3, "main.timeline.timeline-2.slot-3",
         {895: "is-paused"})],
    "echo_show_demo": [
        ("Main_Artboard", "AI Idle", 24, "main-artboard.timeline.ai-idle.slot-24",
         {752: "inner"}),
        ("weather Kids", "Moon", 7, "weather-kids.timeline.moon.slot-7",
         {238: "nested-value"}),
        ("Main_Artboard", "DefaultMode", 79,
         "main-artboard.timeline.default-mode.slot-79", {272: "style-id"})],
    "component_stateful_vm_instance_2": [
        ("Artboard", "Timeline 1", 5, "artboard.timeline.timeline-1.slot-5",
         {593: "property-value"})],
    # ScrollConstraint 891 (inventory_demo_test_v2 ItemGrid) stays
    # table-covered but oracle-blocked: live rive-cpp asserts
    # (!m_content) in FileAssetImporter on this file's embedded
    # FileAssetContents during File::import — an oracle-side import
    # quirk, not a track-semantics gap.
}

# KeyFrameCallback fires through reportKeyedCallbacks on key-time crossings —
# no stored value. Each case verifies count and summed deltas per interval.
CALLBACK_CASES = {
    "ball_test": [
        ("Nested Artboard 2", "Bounce", 1, "nested-artboard-2.timeline.bounce.slot-1",
         395, "trigger")],
    "sound": [
        ("New Artboard", "hover", 5, "new-artboard.timeline.hover.slot-5",
         395, "trigger")],
    "stateful_keyed_trigger": [
        ("Artboard", "Timeline 1", 6, "artboard.timeline.timeline-1.slot-6",
         1016, "fire")],
    "custom_property_trigger": [
        ("Main", "Timeline 1", 7, "main.timeline.timeline-1.slot-7",
         869, "fire")],
    "hunter_x_demo": [
        ("Animation", "in", 45, "animation.timeline.in.slot-45",
         401, "fire")],
}


def check_discrete(work):
    dwork = work / "discrete"
    dwork.mkdir()
    observer = router.reference(dwork, Path(__file__).with_name("observe_discrete.cpp").resolve())
    imports = ["import std/io", "import std/string"]
    calls = []
    expected = []
    assets = RIVE / ASSET.parent
    times = [0, 125, 499, 500, 501, 999, 1000, 1100, 500, 0]
    blends = [(0.0, 1.0), (0.25, 0.5), (0.75, 0.5), (0.25, 0.0)]
    id_blends = [(0.0, 1.0), (3.0, 0.5), (4294967295.0, 0.0)]
    uint_blends = [(0.0, 1.0), (255.0, 0.5), (128.0, 0.25)]
    bool_blends = [(0.0, 1.0), (1.0, 0.5)]
    string_blends = [(0.0, 1.0), (0.0, 0.0)]
    for stem, selections in DISCRETE_CASES.items():
        asset = assets / f"{stem}.riv"
        decoded = decode(asset)
        source, ease = generate_tracks(decoded, [s[:3] for s in selections])
        equal(generate_tracks(decode(asset), [s[:3] for s in selections]), (source, ease), stem)
        (work / f"{stem}.k").write_text(source)
        if ease:
            (work / f"{stem}.kz").write_text(ease)
        imports.append(f"import app/{stem}")
        for board, animation, slot, prefix, *rest in selections:
            props = rest[0] if len(rest) == 1 and isinstance(rest[0], dict) else None
            if props is None:
                continue  # callback case — handled by check_callbacks
            _, pfields = tracks(decoded, board, animation, slot)
            for key, spec in props.items():
                kind = pfields[key][0]
                name = f"app/{stem}:{prefix}.{spec}"
                if kind == "callback":
                    continue
                prop_blends = {"id": id_blends, "uint": uint_blends,
                               "bool": bool_blends, "string": string_blends,
                               }.get(kind, blends)
                for base, mix in prop_blends:
                    base_tok = "x" if kind == "string" else repr(base)
                    inputs = "".join(f"{key} {ms} {base_tok} {mix}\n" for ms in times)
                    rows = subprocess.check_output(
                        [observer, asset, board, animation, str(slot)],
                        input=inputs, text=True).splitlines()
                    equal(len(rows), len(times), f"{prefix}.{spec}")
                    if kind == "string":
                        # The tor emits a first-appearance table index; the
                        # oracle prints the live string. Map oracle strings
                        # back through the same table before comparing.
                        cols, _ = tracks(decoded, board, animation, slot)
                        strings = list(dict.fromkeys(v for _, v, _, _ in cols[key]))
                        index_of = {v: i for i, v in enumerate(strings)}
                        try:
                            values = [float(index_of[row]) for row in rows]
                        except KeyError as error:
                            raise ValueError((name, "oracle string not in table", error))
                    else:
                        values = list(map(float, rows))
                    expected.append((name, base, mix, values))
                    calls.append(f"{name}(ms, base: {base}, mix: {mix}): value\n"
                                 '    |> std/io:print.ln("{{ value:f }}")')
    rows = replay_samples(work, imports, calls, times)
    equal(len(rows), len(times)*len(calls), "discrete sample count")
    worst = 0
    for i, line in enumerate(rows):
        step, col = divmod(i, len(calls))
        name, base, mix, values = expected[col]
        error = abs(float(line)-values[step])
        if not error <= reversal.LIMIT:
            raise ValueError((name, times[step], base, mix, line, values[step]))
        worst = max(worst, error)
    print(f"Matched {len(rows)} discrete samples across {len(DISCRETE_CASES)} assets, "
          f"max error {worst:.8f}", flush=True)


def check_callbacks(work):
    observer = router.reference(work, Path(__file__).with_name("observe_callbacks.cpp").resolve())
    imports = ["import std/io", "import std/string"]
    calls = []
    expected = []
    assets = RIVE / ASSET.parent
    for stem, selections in CALLBACK_CASES.items():
        asset = assets / f"{stem}.riv"
        decoded = decode(asset)
        source, ease = generate_tracks(decoded, [s[:3] for s in selections])
        equal(generate_tracks(decode(asset), [s[:3] for s in selections]), (source, ease), stem)
        (work / f"{stem}.k").write_text(source)
        if ease:
            (work / f"{stem}.kz").write_text(ease)
        imports.append(f"import app/{stem}")
        for board, animation, slot, prefix, prop, field in selections:
            cols, _ = tracks(decoded, board, animation, slot)
            keys = cols[prop]
            times = sorted(k[0] for k in keys)
            # Probe points sit on key times and just past them — the
            # closestFrameIndex edges live within a millisecond of a key.
            points = {0.0, times[-1] + 1000.0}
            for t in times:
                points.add(t)
                if t > 0:
                    points.add(t - 1.0)
                points.add(t + 1.0)
            points = sorted(points)
            if len(points) > 14:
                points = sorted({0.0, times[-1] + 1000.0} | set(times)
                                | {max(0.0, times[0] - 1.0), times[-1] + 1.0})
            intervals = [(a, b) for a in points for b in points]
            for a, b in intervals:
                # The oracle speaks seconds; the generated tors speak ms.
                inputs = f"{a / 1000.0} {b / 1000.0}\n"
                count, dsum = subprocess.check_output(
                    [observer, asset, board, animation, str(slot), str(prop)],
                    input=inputs, text=True).split()
                # Model tors work in ms; the oracle reports seconds.
                expected.append((f"{prefix}.{field}-fires", a, b, float(count)))
                expected.append((f"{prefix}.{field}-deltas", a, b, float(dsum) * 1000.0))
                calls.append(f"app/{stem}:{prefix}.{field}-fires("
                             f"from_ms: {a}, to_ms: {b}): value\n"
                             '    |> std/io:print.ln("{{ value:f }}")')
                calls.append(f"app/{stem}:{prefix}.{field}-deltas("
                             f"from_ms: {a}, to_ms: {b}): value\n"
                             '    |> std/io:print.ln("{{ value:f }}")')
    # One input line fires every interval probe once; calls carry literal
    # from/to pairs so no pair parsing is needed.
    body = "\n".join(f"tor probe-{i} {{ n: u64 }}\nprobe-{i} = {call}"
                     for i, call in enumerate(calls))
    chain = "\n        |> ".join(f"probe-{i}(n: @as(u64, @intCast(n)))"
                              for i in range(len(calls)))
    caller = "\n".join(imports) + "\n" + body + f"""
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> {chain}
    | err _ |> std/io:print.ln("invalid time")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")
"""
    rows = router.replay(build(work, caller), [0])
    equal(len(rows), len(calls), "callback sample count")
    worst = 0
    for i, line in enumerate(rows):
        name, a, b, value = expected[i]
        # Fire counts are integers and compare exactly; deltas sum f32
        # seconds in the oracle against f64 ms in the model, so they get a
        # wider bound that still catches any missed or extra key crossing.
        limit = reversal.LIMIT if name.endswith("-fires") else 0.02
        error = abs(float(line) - value)
        if not error <= limit:
            raise ValueError((name, a, b, line, value))
        worst = max(worst, error)
    print(f"Matched {len(rows)} callback samples across {len(CALLBACK_CASES)} assets, "
          f"max error {worst:.8f}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preview", type=Path)
    parser.add_argument("--tracks-only", action="store_true")
    args = parser.parse_args()
    if args.tracks_only and args.preview:
        parser.error("--preview requires the router and reversal cases")
    with TemporaryDirectory() as tmp:
        check_tracks(Path(tmp))
    with TemporaryDirectory() as tmp:
        check_discrete(Path(tmp))
    with TemporaryDirectory() as tmp:
        check_callbacks(Path(tmp))
    if args.tracks_only:
        sys.exit(0)
    with TemporaryDirectory() as tmp:
        traces = routers(Path(tmp))
    with TemporaryDirectory() as tmp:
        samples = motion(Path(tmp))
    if args.preview:
        template = Path(__file__).with_name("replay.html").read_text()
        data = json.dumps(dict(traces=traces, motion=samples), allow_nan=False)
        args.preview.write_text(template.replace("/*DATA*/null", data))
    print("Headless comparison passed")
