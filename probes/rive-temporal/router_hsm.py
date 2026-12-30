"""Lower a .riv VM router to named Koru store and HSM declarations.

One layer per board, one trigger and one Boolean per VM, pose names by default.
Transitions have zero or one guard and at most one Boolean write. No exit
actions, interruption, or nested layers. compose() additionally accepts a single
Node with linear x tracks per animated board, before the first loop. Handles are
board-local. create traps on exhaustion. Advance with nonnegative ms.
"""
import argparse
from dataclasses import dataclass
from pathlib import Path

from import_riv import MIX, Reader, alias, decode, fields, generate_tracks, tracks


@dataclass(frozen=True)
class Edge:
    target: int
    duration: int
    guard: str
    action: tuple | None


class GraphReader(Reader):
    def edge(self):
        fields = self.take("StateTransition", optional=[151, 158])
        action = self.action("transition") if self.peek() == "BindablePropertyBoolean" else None
        guard = "always"
        if self.peek() == "TransitionViewModelCondition":
            if self.objects[self.index]["props"]:
                self.guard(trigger=True)
                guard = "trigger"
            else:
                if self.index + 4 >= len(self.objects):
                    raise ValueError("truncated Boolean condition")
                value = bool(self.objects[self.index + 4]["props"])
                self.guard(value=value)
                guard = "set" if value else "clear"
        return Edge(fields.get(151, -1), fields.get(158, 0), guard, action)

    def board(self):
        board = alias(self.name("Artboard", 4, {583: 0}, [7, 8]))
        labels = []
        while self.peek() == "LinearAnimation":
            labels.append(self.name("LinearAnimation", 55, optional=[59]))
        machine = alias(self.name("StateMachine", 55))
        layer = self.name("StateMachineLayer", 138)
        special, poses, writes, edges = {}, {}, {}, {}
        while self.peek() in ("EntryState", "AnyState", "ExitState", "AnimationState"):
            kind = self.peek()
            index = len(edges)
            if kind == "AnimationState":
                animation = self.take(kind, optional=[149]).get(149, -1)
                if not 0 <= animation < len(labels):
                    raise ValueError(f"{board}: invalid animation {animation}")
                poses[index] = labels[animation]
                if self.peek() == "BindablePropertyBoolean":
                    writes[index] = self.action("state")[1]
            else:
                self.take(kind)
                if kind in special:
                    raise ValueError(f"{board}: duplicate {kind}")
                special[kind] = index
            edges[index] = []
            while self.peek() == "StateTransition":
                edges[index].append(self.edge())
        if len(special) != 3 or edges[special["ExitState"]]:
            raise ValueError(f"{board}: expected entry, any and inert exit")
        entry = special["EntryState"]
        if len(edges[entry]) != 1 or edges[entry][0].guard != "always":
            raise ValueError(f"{board}: expected one unconditional entry")
        for outgoing in edges.values():
            for edge in outgoing:
                if edge.target not in poses:
                    raise ValueError(f"{board}: invalid pose target {edge.target}")
        return board, machine, layer, entry, special["AnyState"], poses, writes, edges


def settle(state, flag, pending, any_state, writes, edges):
    # Specialize the run-to-completion search at import time. Only the
    # final Boolean is observable in this closed VM (no external listeners).
    previous = None
    seen = set()
    while True:
        key = state, flag, pending
        if key in seen or len(seen) >= 100:
            raise ValueError(f"non-settling router at {key}")
        seen.add(key)
        guards = {"always": True, "trigger": pending, "set": flag, "clear": not flag}
        edge = next((e for origin in (any_state, state) for e in edges[origin]
                     if e.target != state and guards[e.guard]), None)
        if edge is None:
            return state, flag, 0, -1, previous, False
        first = previous is None
        previous, state = state, edge.target
        if edge.guard == "trigger":
            pending = 0
        flag = writes.get(state, flag)
        finish = -1
        if edge.action:
            when, value = edge.action
            if when == "start" or not edge.duration:
                flag = value
            else:
                finish = value
        if edge.duration:
            return state, flag, edge.duration, finish, previous, first


def branch(test, yes, no):
    if yes == no:
        return yes
    def indent(body):
        return body.replace("\n", "\n    ")
    return f"|> if({test})\n    | then {indent(yes)}\n    | else {indent(no)}"


def emit(schema, capacity, number, board, machine, layer, entry, any_state, poses, writes, edges, slot=None):
    vm, trigger, bit = schema
    store = f"{board}.store.{vm}"
    advance = f"{board}.hsm.{machine}"
    table = f"activation{number}"
    row = f"{table}[instance]"

    extra = seed = clock = sample = ""
    if slot is not None:
        if edges[entry][0].duration or any(e.duration for e in edges[any_state]):
            raise ValueError(f"{board}: timed entry or Any State has no fixed outgoing pose")
        extra = ", prior: i64, elapsed: f64, outgoing: f64"
        seed = ", prior: 0, elapsed: 0.0, outgoing: 0.0"
        clock = (f"std/store:stored {{ {row}.elapsed: {row}.elapsed + ms, "
                 f"{row}.outgoing: {row}.outgoing + ms }}\n    |> ")
        sample = sampler(board, poses, row, slot)

    def result(state, flag, pending):
        target, ready, duration, finish, previous, first = settle(
            state, flag, pending, any_state, writes, edges)
        reset = ""
        if slot is not None and previous is not None:
            # A pose entered during this search has no elapsed time yet.
            age = f"{row}.elapsed" if first else "0.0"
            reset = f", {row}.prior: {previous}, {row}.outgoing: {age}, {row}.elapsed: 0.0"
        return (f"|> std/store:stored {{ {row}.state: {target}, {row}.flag: {ready}, "
                f"{row}.duration: {duration}.0, {row}.finish: {finish}, {row}.phase: 0.0{reset} }}")

    def decision(state):
        def test(flag):
            return branch(f"{row}.pending == 1", result(state, flag, 1), result(state, flag, 0))
        return branch(f"{row}.flag == 1", test(1), test(0))

    select = decision(entry)
    pose = None
    for index, label in reversed(poses.items()):
        cond = f"{row}.state == {index}"
        select = branch(cond, decision(index), select)
        value = f'-> "{label}"'
        pose = value if pose is None else branch(cond, value, pose)
    return f"""
// {board} / {machine} / {layer}
~std/store:new({table}, capacity: {capacity}) {{
    state: i64, pending: i64, flag: i64, duration: f64, phase: f64, finish: i64{extra}
}}
~pub tor {board}.create {{}} -> i64
~{board}.create = std/store:insert({table}) {{ state: {entry}, pending: 0, flag: 0, duration: 0.0, phase: 0.0, finish: -1{seed} }}
    | row h -> h

~pub tor {board}.take {{ instance: i64 }}
~{board}.take = std/store:take({row})
    | item gone |> _

~pub tor {store}.{trigger} {{ instance: i64 }}
~{store}.{trigger} = std/store:stored {{ {row}.pending: 1 }}

~pub tor {store}.{bit} {{ instance: i64 }} -> bool
~{store}.{bit} -> {row}.flag == 1

~tor {board}-tick {{ instance: i64, ms: f64 }}
~{board}-tick = if({row}.duration > 0.0)
    | then |> mix-phase(phase: {row}.phase, ms, duration: {row}.duration): p
        |> std/store:stored {{ {row}.phase: p }}
        |> if(p >= 1.0)
            | then |> std/store:stored {{ {row}.duration: 0.0 }}
                |> if({row}.finish >= 0)
                    | then |> std/store:stored {{ {row}.flag: {row}.finish }}

~tor {board}-select {{ instance: i64 }}
~{board}-select = {select.removeprefix("|> ")}

~tor {board}-settle {{ instance: i64 }}
~{board}-settle = if({row}.duration == 0.0)
    | then |> {board}-select(instance)

~pub tor {advance} {{ instance: i64, ms: f64 }} -> string
~{advance} = {clock}{board}-tick(instance, ms)
    |> {board}-settle(instance)
    |> std/store:stored {{ {row}.pending: 0 }}
    {pose}
{sample}"""


def sampler(board, poses, row, slot):
    select = None
    for index, name in reversed(poses.items()):
        track = f"app/poses:{board}.timeline.{alias(name)}.slot-{slot}.x"
        value = f"|> {track}(ms, base, mix): v -> v"
        select = value if select is None else branch(f"state == {index}", value, select)
    return f"""
~tor {board}-pose {{ state: i64, age: f64, base: f64, mix: f64 }} -> f64
~{board}-pose = local-ms(age): ms
    {select}

~pub tor {board}.slot-{slot}.x {{ instance: i64 }} -> f64
~{board}.slot-{slot}.x = if({row}.duration > 0.0)
    | then |> {board}-pose(state: {row}.prior, age: {row}.outgoing, base: 0.0, mix: 1.0): fromx
        |> {board}-pose(state: {row}.state, age: {row}.elapsed, base: fromx, mix: {row}.phase): blended -> blended
    | else |> {board}-pose(state: {row}.state, age: {row}.elapsed, base: 0.0, mix: 1.0): x -> x
"""


LOCAL = """
~import app/poses
~tor local-ms { age: f64 } -> u64
~proc local-ms|zig {
    if (!(age >= 0 and age < 1000 and @floor(age) == age)) @panic("expected integral local ms before wrap");
    return @intFromFloat(age);
}
"""


def compose(decoded, capacity=64):
    """Return scene.kz and poses.k. Only plain 60-frame, 60 Hz loops."""
    reader = GraphReader(decoded)
    graph, slots, selections = [], {}, []
    while reader.peek() != "EOF":
        obj = reader.objects[reader.index]
        graph.append(obj)
        reader.index += 1
        if obj["type_name"] != "Artboard" or reader.peek() != "Node":
            continue
        board = fields(obj).get(4, "")
        slot = reader.objects[reader.index]["slot"]
        reader.take("Node", {5: 0})
        slots[alias(board)] = slot
        while reader.peek() == "LinearAnimation":
            graph.append(reader.objects[reader.index])
            label = reader.name("LinearAnimation", 55, {59: 1})
            selection = board, label, slot
            columns = tracks(decoded, *selection)
            keys = columns.get(13, [])
            if (set(columns) != {13} or keys[0][0] != 0 or keys[-1][0] > 1000
                    or any(k[2] != 1 for k in keys[:-1])):
                raise ValueError(f"{selection}: expected linear x from zero within one second")
            selections.append(selection)
            reader.take("KeyedObject", {51: slot})
            reader.take("KeyedProperty", {53: 13})
            while reader.peek() == "KeyFrameDouble":
                reader.take("KeyFrameDouble", optional=[67, 68, 70])
    if not selections:
        raise ValueError("no animated boards")
    return generate({"objects": graph}, capacity, slots), generate_tracks(decoded, selections)


def generate(decoded, capacity=64, slots=None):
    if capacity < 2:
        raise ValueError("activation handles require capacity >= 2")
    reader = GraphReader(decoded)
    schema = reader.schema()
    boards = {}
    while reader.peek() != "EOF":
        board = reader.board()
        if board[0] in boards:
            raise ValueError(f"artboard collision: {board[0]}")
        boards[board[0]] = emit(schema, capacity, len(boards), *board, slot=(slots or {}).get(board[0]))
    if not boards:
        raise ValueError("no router artboards")
    return "~import std/store\n" + (LOCAL if slots else "") + MIX + "".join(boards.values())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--capacity", type=int, default=64)
    args = parser.parse_args()
    print(generate(decode(args.asset), args.capacity), end="")
