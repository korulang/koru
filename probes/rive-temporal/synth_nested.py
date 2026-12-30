"""Synthesize a nested variant of state_action_vm_sync's decoded object stream.

Main (board 0) keeps the StateEnter graph and gains one NestedArtboard ->
NestedStateMachine placement targeting Child (board 1), which carries the
TransitionEnd graph. Used to exercise router_hsm.generate() tree mode before
a real .riv exists.
"""
import copy
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from import_riv import decode, RIVE


def prop(key, name, field, value):
    return {"key": key, "name": name, "field": field, "value": value}


def obj(type_key, type_name, slot, props):
    return {"type_key": type_key, "type_name": type_name, "parent": -1,
            "parent_obj": -1, "style_obj": -1, "slot": slot, "props": props}


def rename(objects, old, new):
    for o in objects:
        for p in o["props"]:
            v = p["value"]
            if "bytes" in v and v["bytes"] == old:
                v["bytes"] = new


def main():
    src = decode(RIVE / "rive-cpp/tests/unit_tests/assets/state_action_vm_sync.riv")
    objects = src["objects"]
    preamble = objects[:7]                       # Backboard..VMInstanceBoolean
    main_board = objects[7]                      # Artboard StateEnter
    main_rest = objects[8:41]                    # anims + StateEnter SM graph
    child_board = objects[41]                    # Artboard TransitionEnd
    child_rest = objects[42:]                    # anims + TransitionEnd SM graph

    rename([main_board], "StateEnter", "Main")
    rename([child_board], "TransitionEnd", "Child")

    nested_artboard = obj(0, "NestedArtboard", 1, [
        prop(4, "Component.name", 1, {"bytes": "ChildField"}),
        prop(5, "NestedArtboard.parentId", 0, {"uint": 0}),
        prop(197, "NestedArtboard.artboardId", 0, {"uint": 1}),
    ])
    nested_sm = obj(0, "NestedStateMachine", 2, [
        prop(4, "Component.name", 1, {"bytes": "Child SM"}),
        prop(5, "NestedAnimation.parentId", 0, {"uint": 1}),
        prop(198, "NestedAnimation.animationId", 0, {"uint": 0}),
    ])

    out = {"objects": preamble + [main_board, nested_artboard, nested_sm]
           + main_rest + [child_board] + child_rest,
           "artboards": src.get("artboards", []),
           "ver_major": src.get("ver_major", 1),
           "ver_minor": src.get("ver_minor", 0)}
    Path("/tmp/nested_vm_sync.decoded.json").write_text(json.dumps(out))
    print("wrote", len(out["objects"]), "objects")


if __name__ == "__main__":
    main()
