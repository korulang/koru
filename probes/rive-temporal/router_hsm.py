"""Lower a .riv VM router to named Koru store and HSM declarations.

One layer per board, one trigger and one Boolean per VM, pose names only.
Transitions have zero or one guard and at most one Boolean write. No exit
actions, interruption, nested layers, or animated property data. Use
import_riv's track path separately for property sampling. Handles are
board-local. create traps on exhaustion. Advance with nonnegative ms.
"""
import argparse
from dataclasses import dataclass
from pathlib import Path

from import_riv import MIX, Reader, alias, decode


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
            return state, flag, 0, -1
        state = edge.target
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
            return state, flag, edge.duration, finish


def branch(test, yes, no):
    if yes == no:
        return yes
    def indent(body):
        return body.replace("\n", "\n    ")
    return f"|> if({test})\n    | then {indent(yes)}\n    | else {indent(no)}"


def emit(schema, capacity, number, board, machine, layer, entry, any_state, poses, writes, edges):
    vm, trigger, bit = schema
    store = f"{board}.store.{vm}"
    advance = f"{board}.hsm.{machine}"
    table = f"activation{number}"
    row = f"{table}[instance]"

    def result(state, flag, pending):
        target, ready, duration, finish = settle(state, flag, pending, any_state, writes, edges)
        return (f"|> std/store:stored {{ {row}.state: {target}, {row}.flag: {ready}, "
                f"{row}.duration: {duration}.0, {row}.finish: {finish}, {row}.phase: 0.0 }}")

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
    state: i64, pending: i64, flag: i64, duration: f64, phase: f64, finish: i64
}}
~pub tor {board}.create {{}} -> i64
~{board}.create = std/store:insert({table}) {{ state: {entry}, pending: 0, flag: 0, duration: 0.0, phase: 0.0, finish: -1 }}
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
~{advance} = {board}-tick(instance, ms)
    |> {board}-settle(instance)
    |> std/store:stored {{ {row}.pending: 0 }}
    {pose}
"""


def generate(decoded, capacity=64):
    if capacity < 1:
        raise ValueError("expected positive capacity")
    reader = GraphReader(decoded)
    schema = reader.schema()
    boards = {}
    while reader.peek() != "EOF":
        board = reader.board()
        if board[0] in boards:
            raise ValueError(f"artboard collision: {board[0]}")
        boards[board[0]] = emit(schema, capacity, len(boards), *board)
    if not boards:
        raise ValueError("no router artboards")
    return "~import std/store\n" + MIX + "".join(boards.values())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--capacity", type=int, default=64)
    args = parser.parse_args()
    print(generate(decode(args.asset), args.capacity), end="")
