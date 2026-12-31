"""Lower a .riv VM router to named Koru store and HSM declarations.

One layer per board, one trigger and one Boolean per VM, pose names by default.
Transitions have zero or one guard and at most one Boolean write. No exit
actions, interruption, or nested layers. compose() additionally accepts a single
Node with linear x tracks per animated board, before the first loop. Handles are
board-local. create traps on exhaustion. Advance with nonnegative ms.

A NestedArtboard placement instantiates its target artboard's state machine
once per NestedStateMachine child. Untargeted artboards that reach a machine
through placements emit one shared store per root: the root row carries the
trigger pulse, the Boolean flag and a flat kid handle per machine row, and
advance walks the instance tree depth-first. Scene components without state
machines are parsed for structure and skipped; nested animation kinds other
than NestedStateMachine, stateful or data-bound placements, nested inputs and
cycles reject the file.
"""
import argparse
from dataclasses import dataclass, field
from pathlib import Path

from import_riv import MIX, Reader, alias, decode, fields, generate_tracks, tracks


@dataclass(frozen=True)
class Edge:
    target: int
    duration: int
    guard: str
    action: tuple | None


@dataclass(frozen=True)
class Placement:
    target: int
    machines: int


@dataclass
class Board:
    name: str
    index: int
    graph: tuple | None
    kids: list = field(default_factory=list)


@dataclass
class Machine:
    path: str
    board: Board
    machine: str
    layer: str
    entry: int
    any_state: int
    poses: dict
    writes: dict
    edges: dict
    flat: int = -1


@dataclass
class Node:
    path: str
    board: Board
    machines: list = field(default_factory=list)
    children: list = field(default_factory=list)


NESTED_ARTBOARD = "NestedArtboard"
NESTED_STATE_MACHINE = "NestedStateMachine"
NESTED_TYPES = {NESTED_ARTBOARD, "NestedArtboardLeaf", "NestedArtboardLayout",
                NESTED_STATE_MACHINE, "NestedSimpleAnimation",
                "NestedRemapAnimation", "NestedLinearAnimation",
                "NestedBool", "NestedNumber", "NestedTrigger"}


class GraphReader(Reader):
    def __init__(self, decoded):
        super().__init__(decoded)
        self.artboard_index = 0
        self.region = {}

    def register(self, slot, index):
        if slot in self.region:
            raise ValueError(f"duplicate scene slot {slot}")
        self.region[slot] = index

    def descendant_of(self, index, ancestor):
        seen = set()
        while index not in seen and index < len(self.objects):
            seen.add(index)
            parent = fields(self.objects[index]).get(5)
            if parent is None:
                return False
            if parent == ancestor:
                return True
            index = self.region.get(parent, -1)
            if index < 0:
                return False
        return False

    def consume(self, index):
        slot = self.objects[index].get("slot", -1)
        if slot >= 0:
            self.register(slot, index)
        self.index = index + 1

    def skip(self, board):
        index = self.index
        self.consume(index)
        slot = self.objects[index].get("slot", -1)
        while slot >= 0 and self.index < len(self.objects) \
                and self.descendant_of(self.index, slot):
            kind = self.peek()
            if kind == NESTED_STATE_MACHINE:
                raise ValueError(f"{board}: nested state machine inside unsupported scene component")
            self.consume(self.index)

    def nested(self, board):
        index = self.index
        props = self.take(self.peek(),
                          optional=[4, 5, 13, 14, 15, 16, 17, 18, 129, 197,
                                    582, 895, 907, 908, 1014])
        slot = self.objects[index].get("slot", -1)
        if slot >= 0:
            self.register(slot, index)
        machines = 0
        while slot >= 0 and self.index < len(self.objects) \
                and self.descendant_of(self.index, slot):
            kind = self.peek()
            if kind == NESTED_STATE_MACHINE:
                nsm = self.take(kind, optional=[4, 5, 198])
                if nsm.get(198, 0) != 0:
                    raise ValueError(f"{board}: nested state machine {nsm.get(198)} unsupported")
                machines += 1
                nslot = self.objects[self.index - 1].get("slot", -1)
                if nslot >= 0:
                    self.register(nslot, self.index - 1)
                if self.index < len(self.objects) and nslot >= 0 \
                        and self.descendant_of(self.index, nslot):
                    raise ValueError(f"{board}: {self.peek()} input on nested state machine")
            elif kind in (NESTED_ARTBOARD, "NestedArtboardLeaf", "NestedArtboardLayout",
                          "NestedBool", "NestedNumber", "NestedTrigger"):
                raise ValueError(f"{board}: {kind} inside nested artboard {index}")
            else:
                self.consume(self.index)
        if not machines:
            return None
        if props.get(5) != 0 or not isinstance(props.get(197), int):
            raise ValueError(f"{board}: nested artboard {index} is not a direct placement")
        if props.get(582) or props.get(1014) or props.get(895):
            raise ValueError(f"{board}: data-bound, stateful or paused nested artboard {index}")
        if props.get(907, 1.0) != 1.0 or props.get(908, 0.0) != 0.0:
            raise ValueError(f"{board}: retimed nested artboard {index}")
        return Placement(props[197], machines)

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

    def machine(self, board, labels):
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
        return machine, layer, entry, special["AnyState"], poses, writes, edges

    vm_artboard = False
    anim_strict = True
    nested_types = frozenset({NESTED_ARTBOARD})

    def board(self):
        required = {} if self.vm_artboard else {583: 0}
        board = alias(self.name("Artboard", 4, required,
                                [7, 8, 11, 12, 13, 14, 196, 236, 494, 583]))
        self.artboard_size = tuple(
            fields(self.objects[self.index - 1]).get(k) for k in (7, 8))
        index = self.artboard_index
        self.artboard_index += 1
        self.region = {0: self.index - 1}
        kids = []
        while self.peek() not in ("LinearAnimation", "StateMachine", "Artboard", "EOF"):
            if self.peek() in self.nested_types:
                placement = self.nested(board)
                if placement is not None:
                    kids.append(placement)
            else:
                for placement in self.skip(board) or ():
                    kids.append(placement)
        labels = []
        # LinearAnimations are followed by flat keyed-track sections
        # (KeyedObject/KeyedProperty/KeyFrame*) that carry no slot links;
        # they are pose data this router does not model — consume and drop.
        while True:
            while self.peek() == "LinearAnimation":
                if self.anim_strict:
                    labels.append(self.name("LinearAnimation", 55, {59: 1}))
                else:
                    labels.append(self.name("LinearAnimation", 55, None,
                                             [56, 57, 58, 59, 60, 61, 62,
                                              376]))
            while self.peek() in ("KeyedObject", "KeyedProperty") \
                    or (self.peek() or "").startswith("KeyFrame"):
                self.consume(self.index)
            if self.peek() != "LinearAnimation":
                break
        graph = self.machine(board, labels) if self.peek() == "StateMachine" else None
        return Board(board, index, graph, kids)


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
~{store}.{bit} = if({row}.flag == 1)
    | then -> true
    | else -> false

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


def tree_node(board, path, ancestry, count, boards):
    if board.index in ancestry:
        raise ValueError(f"nested artboard cycle at {board.name}")
    ancestry = ancestry | {board.index}
    node = Node(path, board)
    if count:
        if board.graph is None:
            raise ValueError(f"{path}: nested state machine without a state machine")
        for j in range(count):
            node.machines.append(Machine(f"{path}.m{j}", board, *board.graph))
    used = {}
    for kid in board.kids:
        target = boards[kid.target]
        seen = used.get(target.name, 0) + 1
        used[target.name] = seen
        child = tree_node(target, f"{path}.{target.name}" + (f"-{seen}" if seen > 1 else ""),
                          ancestry, kid.machines, boards)
        node.children.append(child)
    return node


def tree_machines(node):
    machines = list(node.machines)
    for child in node.children:
        machines.extend(tree_machines(child))
    return machines


def emit_tree(schema, capacity, number, root):
    vm, trigger, bit = schema
    table = f"tree{number}"
    row = f"{table}[instance]"
    rrow = f"{table}[root]"
    machines = tree_machines(root)
    count = len(machines)
    kids = "".join(f", kid{i}: i64" for i in range(count))
    parts = [f"""
// {root.board.name} nested tree, {count} machines
~std/store:new({table}, capacity: {capacity}) {{
    state: i64, pending: i64, flag: i64, duration: f64, phase: f64, finish: i64{kids}
}}
"""]

    for machine in machines:
        board = machine.board

        def decide(state, flag, pending):
            target, ready, duration, finish, _, _ = settle(
                state, flag, pending, machine.any_state, machine.writes, machine.edges)
            return (f"|> std/store:stored {{ {row}.state: {target}, {row}.duration: {duration}.0, "
                    f"{row}.finish: {finish}, {row}.phase: 0.0 }}\n"
                    f"    |> std/store:stored {{ {rrow}.flag: {ready} }}")

        def pick(state):
            def test(flag):
                return branch(f"{rrow}.pending == 1", decide(state, flag, 1),
                              decide(state, flag, 0))
            return branch(f"{rrow}.flag == 1", test(1), test(0))

        select = pick(machine.entry)
        pose = None
        for index, label in reversed(machine.poses.items()):
            cond = f"{row}.state == {index}"
            select = branch(cond, pick(index), select)
            value = f'-> "{label}"'
            pose = value if pose is None else branch(cond, value, pose)
        spawn_kids = ", ".join(f"kid{i}: -1" for i in range(count))
        parts.append(f"""
// {board.name} / {machine.machine} / {machine.layer}
~tor {machine.path}-spawn {{}} -> i64
~{machine.path}-spawn = std/store:insert({table}) {{ state: {machine.entry}, pending: 0, flag: 0, duration: 0.0, phase: 0.0, finish: -1{kids and ', ' + spawn_kids} }}
    | row h -> h

~tor {machine.path}-tick {{ instance: i64, root: i64, ms: f64 }}
~{machine.path}-tick = if({row}.duration > 0.0)
    | then |> mix-phase(phase: {row}.phase, ms, duration: {row}.duration): p
        |> std/store:stored {{ {row}.phase: p }}
        |> if(p >= 1.0)
            | then |> std/store:stored {{ {row}.duration: 0.0 }}
                |> if({row}.finish >= 0)
                    | then |> std/store:stored {{ {rrow}.flag: {row}.finish }}

~tor {machine.path}-select {{ instance: i64, root: i64 }}
~{machine.path}-select = {select.removeprefix("|> ")}

~tor {machine.path}-settle {{ instance: i64, root: i64 }}
~{machine.path}-settle = if({row}.duration == 0.0)
    | then |> {machine.path}-select(instance, root)

~tor {machine.path}-step {{ instance: i64, root: i64, ms: f64 }}
~{machine.path}-step = {machine.path}-tick(instance, root, ms)
    |> {machine.path}-settle(instance, root)

~tor {machine.path}-take {{ instance: i64 }}
~{machine.path}-take = std/store:take({row})
    | item gone |> _

~tor {machine.path}-pose {{ instance: i64 }} -> string
~{machine.path}-pose = {pose.removeprefix("|> ")}
""")

    def walk(node, is_root):
        calls = [f"{m.path}-step(instance: {table}[root].kid{m.flat}, root, ms)"
                 for m in node.machines]
        calls += [f"{c.path}-advance(root, ms)" for c in node.children
                  if c.machines or c.children]
        if calls:
            body = "\n    |> ".join(calls)
            if is_root:
                body += f"\n    |> std/store:stored {{ {rrow}.pending: 0 }}"
            parts.append(f"~tor {node.path}-advance {{ root: i64, ms: f64 }}\n"
                         f"~{node.path}-advance = {body}\n")
        takes = [f"{m.path}-take(instance: {table}[root].kid{m.flat})"
                 for m in node.machines]
        takes += [f"{c.path}-take-kids(root)" for c in node.children
                  if c.machines or c.children]
        if takes:
            parts.append(f"~tor {node.path}-take-kids {{ root: i64 }}\n"
                         f"~{node.path}-take-kids = " + "\n    |> ".join(takes) + "\n")
        for child in node.children:
            walk(child, False)

    walk(root, True)
    spawns = "\n    |> ".join(f"{m.path}-spawn(): k{m.flat}" for m in machines)
    kid_inits = ", ".join(f"kid{i}: k{i}" for i in range(count))
    first = machines[0]
    hsm = (f"{root.board.name}.hsm.{root.board.graph[0]}" if root.board.graph
           else f"{root.board.name}.hsm.{first.board.graph[0]}")
    settles = "\n".join(f"    |> {root.path}-advance(root: instance, ms: 0.0)" for _ in range(5))
    parts.append(f"""
// {root.board.name} activation
~pub tor {root.board.name}.create {{}} -> i64
~{root.board.name}.create = {spawns}
    |> std/store:insert({table}) {{ state: 0, pending: 0, flag: 0, duration: 0.0, phase: 0.0, finish: -1, {kid_inits} }}
    | row h -> h

~pub tor {root.board.name}.take {{ instance: i64 }}
~{root.board.name}.take = {root.path}-take-kids(root: instance)
    |> std/store:take({row})
    | item gone |> _

~pub tor {root.board.name}.store.{vm}.{trigger} {{ instance: i64 }}
~{root.board.name}.store.{vm}.{trigger} = std/store:stored {{ {row}.pending: 1 }}

~pub tor {root.board.name}.store.{vm}.{bit} {{ instance: i64 }} -> bool
~{root.board.name}.store.{vm}.{bit} = if({row}.flag == 1)
    | then -> true
    | else -> false

~pub tor {hsm} {{ instance: i64, ms: f64 }} -> string
~{hsm} = {root.path}-advance(root: instance, ms){settles}
    |> {first.path}-pose(instance: {row}.kid{first.flat})
""")
    for machine in machines:
        parts.append(f"""~pub tor {root.board.name}-pose-{machine.flat} {{ instance: i64 }} -> string
~{root.board.name}-pose-{machine.flat} = {machine.path}-pose(instance: {row}.kid{machine.flat})
""")
    return "".join(parts)


def compose(decoded, capacity=64):
    """Return scene.kz and poses.k. Only plain 60-frame, 60 Hz loops."""
    if any(obj["type_name"] in NESTED_TYPES for obj in decoded["objects"]):
        raise ValueError("compose does not support nested artboards")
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
            columns, _ = tracks(decoded, *selection)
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
    poses_source, ease = generate_tracks(decoded, selections)
    if ease:
        raise ValueError("compose does not support eased tracks")
    return generate({"objects": graph}, capacity, slots), poses_source


def generate(decoded, capacity=64, slots=None):
    if capacity < 2:
        raise ValueError("activation handles require capacity >= 2")
    reader = GraphReader(decoded)
    schema = reader.schema()
    boards = []
    while reader.peek() != "EOF":
        board = reader.board()
        if board.name in {b.name for b in boards}:
            raise ValueError(f"artboard collision: {board.name}")
        boards.append(board)
    if not boards:
        raise ValueError("no router artboards")
    if slots is not None and any(board.kids for board in boards):
        raise ValueError("slots do not support nested artboards")
    for board in boards:
        for kid in board.kids:
            if not 0 <= kid.target < len(boards):
                raise ValueError(f"{board.name}: invalid nested target {kid.target}")
    targeted = {kid.target for board in boards for kid in board.kids}
    parts, flat, trees = [], 0, 0
    for board in boards:
        if board.index in targeted:
            continue
        if board.kids:
            count = 1 if board.graph is not None else 0
            root = tree_node(board, board.name, frozenset(), count, boards)
            machines = tree_machines(root)
            for flat_index, machine in enumerate(machines):
                machine.flat = flat_index
            parts.append(emit_tree(schema, capacity, trees, root))
            trees += 1
        elif board.graph is not None:
            parts.append(emit(schema, capacity, flat, board.name, *board.graph,
                              slot=(slots or {}).get(board.name)))
            flat += 1
    if not parts:
        raise ValueError("no router artboards")
    return "~import std/store\n" + (LOCAL if slots else "") + MIX + "".join(parts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--capacity", type=int, default=64)
    args = parser.parse_args()
    print(generate(decode(args.asset), args.capacity), end="")
