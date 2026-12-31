"""Dynamic VM/Solo slice — importer-owned static surface (arc-1).

Extends the closed trigger+Boolean router to the import-time-decidable
surface of live Rive files: typed ViewModel fields (bool, number, color,
enum, trigger), state-machine inputs (bool, number, trigger), input and
ViewModel transition conditions, listener writes (ListenerBoolChange,
ListenerNumberChange, ListenerTriggerChange, ListenerViewModelChange,
StateMachineFireTrigger), entry/state/transition action sets, and
data-bound Solo activeComponentId collapse fields.

Store shape: ONE table per file. Machine instances get one row each; a
single "vm row" carries the shared ViewModel fields (vm*), the global
change counter (chg), Solo active-member indices (sd*), and the kid*
handles to every machine row. The public instance handle IS the vm row,
matching Rive's file-global ViewModelInstance + changeSequence model.

Dispatch: generate() routes a file here when it carries any marker the
static parser cannot express. Multi-root dynamic files (more than one
untargeted machine-bearing artboard) reject loudly.
"""
from dataclasses import dataclass, field

from import_riv import Reader, alias, fields
from router_hsm import (GraphReader, Board, Node, Machine, Placement,
                        NESTED_ARTBOARD, NESTED_STATE_MACHINE, branch,
                        tree_machines, generate as _hsm_generate)

# ---------------------------------------------------------------------------
# Type tables
# ---------------------------------------------------------------------------

INPUT_TYPES = {"StateMachineBool": "bool", "StateMachineNumber": "number",
               "StateMachineTrigger": "trigger"}

LISTENER_INPUT = {"ListenerBoolChange": ("bool", 228),
                  "ListenerNumberChange": ("number", 229),
                  "ListenerTriggerChange": ("trigger", None)}

BINDABLE_KIND = {
    "BindablePropertyBoolean": "bool",
    "BindablePropertyNumber": "number",
    "BindablePropertyInteger": "integer",
    "BindablePropertyColor": "color",
    "BindablePropertyEnum": "enum",
    "BindablePropertyString": "string",
    "BindablePropertyId": "id",
    "BindablePropertyTrigger": "trigger",
    "BindablePropertyViewModel": "viewmodel",
    "BindablePropertyArtboard": "artboard",
    "BindablePropertyAsset": "asset",
    "BindablePropertyAssetImage": "asset",
    "BindablePropertyAssetFont": "asset",
    "BindablePropertyAssetBlob": "asset",
    "BindablePropertyList": "list",
}
BINDABLE_VALUE = {"bool": 634, "number": 636, "color": 638, "enum": 637,
                  "string": 635, "id": 596, "trigger": None,
                  "integer": 686}
BINDABLE_COMPAT = {"bool": {"bool"}, "number": {"number"}, "integer": {"number"},
                   "color": {"color"}, "enum": {"enum"}}

VM_PROP_KIND = {
    "ViewModelPropertyBoolean": "bool",
    "ViewModelPropertyNumber": "number",
    "ViewModelPropertyColor": "color",
    "ViewModelPropertyEnum": "enum",
    "ViewModelPropertyEnumCustom": "enum",
    "ViewModelPropertyEnumSystem": "enum",
    "ViewModelPropertyString": "string",
    "ViewModelPropertyTrigger": "trigger",
    "ViewModelPropertyList": "list",
    "ViewModelPropertyViewModel": "viewmodel",
    "ViewModelPropertyArtboard": "artboard",
    "ViewModelPropertyAsset": "asset",
    "ViewModelPropertyAssetImage": "asset",
    "ViewModelPropertyAssetFont": "asset",
    "ViewModelPropertyAssetBlob": "asset",
    "ViewModelPropertySymbol": "symbol",
    "ViewModelPropertySymbolListIndex": "symbolindex",
}
VM_INST = {
    "ViewModelInstanceBoolean": ("bool", 593),
    "ViewModelInstanceNumber": ("number", 575),
    "ViewModelInstanceColor": ("color", 555),
    "ViewModelInstanceEnum": ("enum", 560),
    "ViewModelInstanceString": ("string", 561),
    "ViewModelInstanceTrigger": ("trigger", 687),
    "ViewModelInstanceList": ("list", 966),
    "ViewModelInstanceListItem": ("listitem", None),
    "ViewModelInstanceSymbol": ("symbol", None),
    "ViewModelInstanceSymbolListIndex": ("symbolindex", 814),
    "ViewModelInstanceViewModel": ("viewmodel", 577),
    "ViewModelInstanceArtboard": ("artboard", 846),
    "ViewModelInstanceAsset": ("asset", 824),
    "ViewModelInstanceAssetImage": ("asset", 824),
    "ViewModelInstanceAssetFont": ("asset", 824),
    "ViewModelInstanceAssetBlob": ("asset", 824),
}
SUPPORTED_VM = {"bool", "number", "color", "enum", "trigger"}
VM_VTYPE = {"bool": "i64", "number": "f64", "color": "i64",
            "enum": "i64", "trigger": "i64"}

TRANSITION_INPUT_COND = {"TransitionBoolCondition", "TransitionNumberCondition",
                         "TransitionTriggerCondition"}
TVM_CONDS = {"TransitionViewModelCondition", "TransitionArtboardCondition"}
_STATE_CHILD = {"StateTransition", "StateMachineFireTrigger"} \
    | set(BINDABLE_KIND) | set(LISTENER_INPUT)
VALUE_COMPARATORS = {
    "TransitionValueBooleanComparator": "bool",
    "TransitionValueNumberComparator": "number",
    "TransitionValueIntegerComparator": "number",
    "TransitionValueColorComparator": "color",
    "TransitionValueEnumComparator": "enum",
    "TransitionValueIdComparator": "id",
    "TransitionValueStringComparator": "string",
    "TransitionValueTriggerComparator": "trigger",
    "TransitionValueArtboardComparator": "artboard",
    "TransitionValueAssetComparator": "asset",
}
COMPARATOR_VALUE = {"bool": 647, "number": 652, "color": 651, "id": 653,
                    "string": 654, "trigger": 689, "enum": 688}
# TransitionConditionOp (transition_condition_op.hpp): eq, neq, <=, >=, <, >
OPS = {0: "==", 1: "!=", 2: "<=", 3: ">=", 4: "<", 5: ">"}

T_DISABLED, T_DURATION_PCT, T_EARLY = 1, 2, 32
T_UNSUPPORTED = 4 | 8 | 16  # EnableExitTime | ExitTimeIsPercentage | PauseOnExit

_BINDABLE_KEYS = sorted({k for k in BINDABLE_VALUE.values() if k is not None})
_COMPARATOR_KEYS = sorted(set(COMPARATOR_VALUE.values()))

NESTED_INPUT_TYPES = {"NestedBool": ("bool", 238), "NestedNumber": ("number", 239),
                      "NestedTrigger": ("trigger", 401)}

# isSoloSetMember exclusions (rive-cpp solo.cpp): constraint/clipping/mask/
# focus/semantic objects never count as solo members.
SOLO_EXCLUDE_NAMES = {"ClippingShape", "LayerMask", "FocusData", "SemanticData"}


def _solo_member(type_name):
    return not (type_name.startswith("Constraint")
                or type_name in SOLO_EXCLUDE_NAMES)

kEmptyId = 0xFFFFFFFF


# ---------------------------------------------------------------------------
# VM model — file-global typed fields
# ---------------------------------------------------------------------------

@dataclass
class DynField:
    seq: int
    column: str
    kind: str
    api: str
    vtype: str
    initial: str


@dataclass
class DynSoloBind:
    direction: str       # 'to-solo' | 'to-vm'
    field: "DynField"
    member_of_index: dict = field(default_factory=dict)


@dataclass
class DynSolo:
    seq: int
    column: str
    name: str
    obj_index: int
    members: list        # (obj_index, member_index, child_name)
    binds: list = field(default_factory=list)
    initial_acid: int = -1
    member_acid: dict = field(default_factory=dict)
    acid_member: dict = field(default_factory=dict)
    initial_member: int = -1
    owner_ab: int = -1      # innermost owning Artboard object index
    root_name: str = ""     # board.name of the root tree containing owner_ab


@dataclass
class VmModel:
    fields: dict = field(default_factory=dict)   # (vmId, propId) -> DynField
    by_api: dict = field(default_factory=dict)
    solos: list = field(default_factory=list)


def _u16path(raw):
    """DataBindPath ids: LEB128 varuint sequence (data_bind_path.cpp)."""
    if not isinstance(raw, str) or not raw:
        raise ValueError(f"view-model path {raw!r} is empty")
    data = raw.encode("latin1")
    out, i = [], 0
    while i < len(data):
        shift = value = 0
        while True:
            b = data[i]
            i += 1
            value |= (b & 0x7F) << shift
            if not b & 0x80:
                break
            shift += 7
            if shift > 28:
                raise ValueError(f"view-model path {raw!r}: varuint overflow")
        out.append(value)
    return out


def _lit(kind, value):
    if kind == "number":
        return repr(float(value if value is not None else 0.0))
    if kind == "bool":
        return "1" if value else "0"
    return str(int(value or 0))


def build_vm(decoded):
    objects = decoded["objects"]
    model = VmModel()
    vms = []
    vm_props = {}
    pending_vm = None
    instances = []
    inst_values = {}
    current_inst = None
    for i, obj in enumerate(objects):
        t = obj.get("type_name")
        if t is None:
            continue
        f = fields(obj)
        if t == "ViewModel":
            pending_vm = len(vms)
            vms.append(i)
            vm_props[pending_vm] = []
        elif t in VM_PROP_KIND and pending_vm is not None:
            pid = len(vm_props[pending_vm])
            vm_props[pending_vm].append((pid, VM_PROP_KIND[t], f.get(557, f"p{pid}")))
        elif t == "ViewModelInstance":
            current_inst = i
            instances.append((i, f.get(566, 0)))
        elif t in VM_INST and current_inst is not None:
            kind, vkey = VM_INST[t]
            prop_id = f.get(554)
            if prop_id is None:
                continue
            value = f.get(vkey) if vkey is not None else None
            inst_values.setdefault(current_inst, {})[prop_id] = (kind, value)
    inst_count = {}
    inst_by_vmid = {}
    for idx, vmid in instances:
        inst_count[vmid] = inst_count.get(vmid, 0) + 1
        inst_by_vmid[vmid] = idx
    seq = 0
    for vmid, inst_idx in inst_by_vmid.items():
        if vmid >= len(vms):
            continue
        if inst_count[vmid] > 1 and any(
                k in SUPPORTED_VM for _, k, _ in vm_props.get(vmid, [])):
            raise ValueError(
                f"view model {vmid}: multiple instances unsupported")
        values = inst_values.get(inst_idx, {})
        for pid, kind, name in vm_props.get(vmid, []):
            if kind not in SUPPORTED_VM:
                continue
            kv, value = values.get(pid, (kind, None))
            if kv != kind:
                raise ValueError(
                    f"vm{vmid} prop{pid}: instance kind {kv} != def {kind}")
            vmname = fields(objects[vms[vmid]]).get(557, f"vm{vmid}")
            api = f"{alias(vmname)}.{alias(name)}"
            if api in model.by_api:
                raise ValueError(f"VM field api collision: {api}")
            fld = DynField(seq, f"vm{seq}", kind, api, VM_VTYPE[kind],
                           _lit(kind, value))
            seq += 1
            model.fields[(vmid, pid)] = fld
            model.by_api[api] = fld
    return model


def _resolve_field(model, raw_path):
    path = _u16path(raw_path)
    if len(path) != 2:
        raise ValueError(f"view-model path length {len(path)} unsupported")
    fld = model.fields.get((path[0], path[1]))
    if fld is None:
        raise ValueError(f"view-model path {path} has no supported field")
    return fld


# ---------------------------------------------------------------------------
# Data-bound Solos — sd{j} = active member index (-1 unresolved)
# ---------------------------------------------------------------------------

def build_solos(decoded, model):
    objects = decoded["objects"]
    i = 0
    while i < len(objects):
        obj = objects[i]
        if obj.get("type_name") != "Solo":
            i += 1
            continue
        f = fields(obj)
        slot = obj.get("slot", -1)
        name = f.get(4, f"solo{i}")
        members = []
        for j in range(i + 1, len(objects)):
            o = objects[j]
            if o.get("type_name") == "Artboard":
                break  # slots/parentIds are per-artboard; never cross over
            of = fields(o)
            if of.get(5) == slot and o.get("slot", -1) >= 0 \
                    and _solo_member(o.get("type_name") or ""):
                members.append((j, len(members), of.get(4, f"m{len(members)}")))
        binds = []
        k = i + 1
        while k < len(objects) and objects[k].get("type_name") == "DataBindContext":
            bf = fields(objects[k])
            if bf.get(586) == 296:
                path = bf.get(588)
                flags = bf.get(587, 0)
                if flags & ~1:
                    raise ValueError(
                        f"solo {name}: bind flags {flags} unsupported")
                direction = "to-vm" if flags & 1 else "to-solo"
                conv = bf.get(660, 0)
                if conv:
                    raise ValueError(f"solo {name}: data converter {conv} unsupported")
                if path is None:
                    raise ValueError(f"solo {name}: bind without view-model path")
                try:
                    fld = _resolve_field(model, path)
                except ValueError:
                    # unresolvable/unsupported source: the bind simply never
                    # establishes, same as a failed runtime bind
                    k += 1
                    continue
                if direction == "to-vm" and fld.kind != "number":
                    k += 1
                    continue
                if direction == "to-solo" and fld.kind not in ("number", "enum"):
                    k += 1
                    continue
                if not members:
                    raise ValueError(f"solo {name}: bind but no members")
                binds.append(DynSoloBind(direction, fld))
            elif bf.get(586) == 273:
                raise ValueError(f"solo {name}: ScriptedTransition bind unsupported")
            k += 1
        # Every Solo is observable surface (oracle exposes all of them);
        # binds that fail to resolve simply never fire, same as runtime.
        solo = DynSolo(len(model.solos), f"sd{len(model.solos)}", name, i,
                       members, binds, f.get(296, -1))
        model.solos.append(solo)
        i += 1
    return model


def finalize_solos(decoded, model):
    """acid = the object's artboard slot — the exporter numbers each
    artboard's object list in stream order and the runtime's idOf() reads
    that same index (verified against live rive-cpp: member kids print as
    slot values)."""
    objects = decoded["objects"]
    # pass 1: segment each object under the latest-seen Artboard; slots are
    # per-artboard, so parent lookups must stay inside the segment. Two
    # passes because parentId can forward-reference (paints serialize after
    # the shapes they belong to).
    seg = [None] * len(objects)
    cur_ab = None
    for i, obj in enumerate(objects):
        if obj.get("type_name") == "Artboard":
            cur_ab = i
        seg[i] = cur_ab
    regions = {}
    for i, obj in enumerate(objects):
        slot = obj.get("slot", -1)
        if slot >= 0 and seg[i] is not None:
            regions.setdefault(seg[i], {})[slot] = i
    owner = [None] * len(objects)
    for i, obj in enumerate(objects):
        if seg[i] is None:
            continue
        cur, seen = i, set()
        while cur is not None and cur not in seen and cur < len(objects):
            seen.add(cur)
            if objects[cur].get("type_name") == "Artboard":
                owner[i] = cur
                break
            parent = fields(objects[cur]).get(5)
            reg = regions.get(seg[cur], {})
            if parent is None or parent not in reg:
                break
            cur = reg[parent]
    for solo in model.solos:
        si = solo.obj_index
        ab = owner[si]
        if ab is None:
            raise ValueError(f"solo {solo.name}: no owning artboard")
        solo.owner_ab = ab
        solo.member_acid = {midx: objects[j].get("slot", -1)
                            for j, midx, _ in solo.members}
        solo.acid_member = {a: m for m, a in solo.member_acid.items() if a >= 0}
        solo.initial_member = solo.acid_member.get(solo.initial_acid, -1)
        for bind in solo.binds:
            if bind.direction == "to-solo" and bind.field.kind == "enum":
                raise ValueError(
                    f"solo {solo.name}: enum-sourced binds unsupported "
                    f"(dataEnum resolution unverified)")
    return model


# ---------------------------------------------------------------------------
# DynReader
# ---------------------------------------------------------------------------

@dataclass
class DynInput:
    kind: str
    name: str
    index: int
    vtype: str
    default: str


@dataclass
class Cond:
    kind: str            # 'input-bool'|'input-number'|'input-trigger'|'vm'|'false'
    input: DynInput = None
    op: int = 0
    value: object = None
    field: DynField = None
    right_field: DynField = None
    right_lit: object = None
    right_kind: str = ""
    shape: str = ""      # resolved: 'number'|'bool'|'uint'|'color'|'string'|'viewmodel'
    ltrunc: bool = False  # left side is an integer bindable: (float)(int)field
    rtrunc: bool = False
    lzero: bool = False   # left bindable failed to bind: reads type default 0
    rzero: bool = False
    lconst: float = None  # left comparand is a compile-time constant
                          # (TransitionPropertyArtboardComparator)


@dataclass
class Write:
    kind: str            # 'vm'|'vm-fire'|'input'|'input-fire'
    column: str = ""     # 'in@{index}' placeholder, resolved at emit
    expr: str = ""
    field: DynField = None


@dataclass
class ActionSet:
    occurs: str
    writes: list = field(default_factory=list)


@dataclass
class DynEdge:
    target: int
    duration: float
    conds: list
    sets: list
    uid: int


@dataclass
class DynState:
    index: int
    kind: str
    anim: int = -1
    edges: list = field(default_factory=list)
    sets: list = field(default_factory=list)


@dataclass
class DynMachine:
    name: str
    layer: str
    inputs: list
    states: list
    entry: int
    any_state: int
    poses: dict
    reads_pending: bool = False
    used_vmtriggers: set = field(default_factory=set)


class DynReader(GraphReader):
    vm_artboard = True
    anim_strict = False
    nested_types = frozenset({NESTED_ARTBOARD, "NestedArtboardLeaf",
                              "NestedArtboardLayout"})

    def __init__(self, decoded, model):
        super().__init__(decoded)
        self.model = model

    def machine(self, board, labels):
        name = alias(self.name("StateMachine", 55))
        inputs = []
        while self.peek() in INPUT_TYPES:
            t = self.peek()
            kind = INPUT_TYPES[t]
            props = self.take(t, optional=[4, 138, 140, 141])
            iname = props.get(138, props.get(4, f"in{len(inputs)}"))
            vtype = "f64" if kind == "number" else "i64"
            if kind == "number":
                default = repr(float(props.get(140, 0.0)))
            elif kind == "bool":
                default = "1" if props.get(141, False) else "0"
            else:
                default = "0"
            inputs.append(DynInput(kind, alias(iname), len(inputs), vtype, default))
        layer = self.name("StateMachineLayer", 138)
        if self.peek() == "StateMachineLayer":
            raise ValueError(f"{board}: multi-layer state machine unsupported")
        states = []
        poses = {}
        uid = 0
        while self.peek() in ("EntryState", "AnyState", "ExitState", "AnimationState"):
            kind = self.peek()
            index = len(states)
            anim = -1
            if kind == "AnimationState":
                props = self.take(kind, optional=[149])
                anim = props.get(149, -1)
                if not 0 <= anim < len(labels):
                    raise ValueError(f"{board}: invalid animation {anim}")
                poses[index] = labels[anim]
            else:
                self.take(kind)
            states.append(DynState(index, {
                "EntryState": "entry", "AnyState": "any",
                "ExitState": "exit", "AnimationState": "anim"}[kind], anim))
            # transitions and state-level action sets may interleave freely
            while self.peek() in _STATE_CHILD:
                if self.peek() == "StateTransition":
                    edge = self._edge(inputs, uid)
                    uid += 1
                    if edge is not None:
                        states[-1].edges.append(edge)
                else:
                    occurs, write = self._action("state", inputs)
                    states[-1].sets.append(ActionSet(occurs, [write]))
        if not states or not any(s.kind == "entry" for s in states):
            raise ValueError(f"{board}: machine without entry state")
        if self.peek() in ("StateMachineListener", "StateMachineListenerSingle") \
                or (self.peek() or "").startswith("ListenerInputType"):
            raise ValueError(
                f"{board}: state machine listeners unsupported "
                f"(input/viewmodel dispatch is consumer-side)")
        entry = next(s.index for s in states if s.kind == "entry")
        any_state = next((s.index for s in states if s.kind == "any"), -1)
        exit_state = next((s.index for s in states if s.kind == "exit"), -1)
        if exit_state >= 0 and states[exit_state].edges:
            raise ValueError(f"{board}: exit state has outgoing transitions")
        valid = {s.index for s in states}
        for s in states:
            for e in s.edges:
                if e.target not in valid:
                    raise ValueError(f"{board}: invalid target {e.target}")
                if e.target == exit_state:
                    raise ValueError(f"{board}: transition to exit state")
        dm = DynMachine(name, layer, inputs, states, entry, any_state, poses)
        for s in states:
            for e in s.edges:
                for c in e.conds:
                    if c.kind != "vm":
                        continue
                    for fld in (c.field, c.right_field):
                        if fld is not None and fld.kind == "trigger":
                            dm.reads_pending = True
                            dm.used_vmtriggers.add(fld.seq)
        return ("__dyn__", dm)

    # -- conditions ---------------------------------------------------------

    def _input_index(self, inputs, input_id):
        if not 0 <= input_id < len(inputs):
            raise ValueError(f"input id {input_id} out of range ({len(inputs)})")
        return inputs[input_id]

    def _kind_ok(self, got, want, where):
        if got != want and not (got == "number" and want == "number"):
            raise ValueError(f"{where}: kind {got} != {want}")

    def _dbc_field(self, expect_source):
        props = self.take("DataBindContext", optional=[586, 587, 588, 660, 243, 37])
        conv = props.get(660, 0)
        if conv:
            raise ValueError(f"data converter {conv} unsupported")
        if expect_source != bool((587 in props) and props[587] & 1):
            raise ValueError(f"DataBindContext direction mismatch 587={props.get(587)}")
        flags = props.get(587, 0)
        if flags & ~1:
            raise ValueError(f"DataBindContext flags 587={flags} unsupported")
        path = props.get(588)
        if path is None:
            raise ValueError("DataBindContext without view-model path")
        return _resolve_field(self.model, path)

    # TransitionViewModelCondition/TransitionArtboardCondition comparator
    # kinds (transition_viewmodel_condition.cpp). Bindable and value
    # comparators resolve to a ComponentComparandKind; number kinds mix,
    # everything else must match exactly or the condition evaluates false.
    _CK = {"bool": "bool", "number": "nd", "integer": "nu", "color": "color",
           "enum": "enum", "string": "string", "trigger": "trigger",
           "viewmodel": "viewmodel", "artboard": "artboard", "asset": "asset"}
    _CK_FIELD = {"bool": "bool", "nd": "number", "nu": "number",
                 "color": "color", "enum": "enum", "trigger": "trigger",
                 "string": "string", "viewmodel": "viewmodel",
                 "artboard": "artboard", "asset": "asset"}
    _VALUE_CK = {"bool": "bool", "number": "nd", "color": "color",
                 "enum": "enum", "string": "string", "trigger": "trigger",
                 "artboard": "artboard", "asset": "asset"}
    # kinds we can actually read: the rest either evaluate false (no
    # comparand kind) or need dynamic structure we don't own.
    _TVMK_OK = {"bool", "nd", "nu", "color", "enum", "trigger"}

    @staticmethod
    def _cond_shape(lk, rk):
        def num(k):
            return k in ("nd", "nu")
        if lk is None or rk is None:
            return "false"
        if num(lk) and num(rk):
            return "uint" if lk == "nu" and rk == "nu" else "number"
        if lk != rk:
            return "false"
        return {"bool": "bool", "color": "color", "enum": "uint",
                "trigger": "uint", "string": "string",
                "viewmodel": "viewmodel"}.get(lk, "false")

    def _cond_side(self, is_right):
        """One comparator side -> (ck, field|None, lit|None, trunc, zero,
        const)."""
        bk = self.peek()
        if bk == "TransitionPropertyViewModelComparator":
            # comparator without a bindable contributes no kind -> false
            self.take(bk)
            return (None, None, None, False, False, None)
        if bk == "TransitionPropertyArtboardComparator":
            # left-only: reads the owning artboard's layoutWidth/Height
            # (artboard_property.hpp). Static per file -> constant.
            if is_right:
                raise ValueError("artboard comparator on right side")
            aprops = self.take(bk, optional=[677])
            ptype = aprops.get(677, 0)
            if ptype not in (0, 1, 2):
                raise ValueError(f"artboard comparator propertyType {ptype}")
            w, h = self.artboard_size
            if w is None or h is None or h == 0:
                raise ValueError("artboard comparator on unsized artboard")
            const = (float(w) if ptype == 0
                     else float(h) if ptype == 1
                     else float(w) / float(h))
            return ("nd", None, None, False, False, const)
        if bk in BINDABLE_KIND:
            bkind = BINDABLE_KIND[bk]
            ck = self._CK.get(bkind)  # 'id'/'list' bindables have no kind
            self.take(bk, optional=_BINDABLE_KEYS)
            field = None
            if self.peek() == "DataBindContext":
                try:
                    f = self._dbc_field(expect_source=False)
                except ValueError:
                    f = None
                if f is not None and ck in self._TVMK_OK \
                        and f.kind == self._CK_FIELD[ck]:
                    field = f
            if self.peek() == "TransitionPropertyViewModelComparator":
                self.take("TransitionPropertyViewModelComparator")
            if ck is None or ck not in self._TVMK_OK:
                return (ck, None, None, False, ck is not None, None)
            return (ck, field, None, bkind == "integer", field is None, None)
        if bk in VALUE_COMPARATORS:
            rkind = VALUE_COMPARATORS[bk]
            ck = self._VALUE_CK.get(rkind)
            rprops = self.take(bk, optional=_COMPARATOR_KEYS)
            if not is_right:
                # literal values only participate on the right
                return (None, None, None, False, False, None)
            vkey = COMPARATOR_VALUE.get(rkind)
            lit = rprops.get(vkey) if vkey is not None else None
            return (ck, None, lit, False, False, None)
        raise ValueError(
            f"TVMC {'right' if is_right else 'left'} comparand {bk} unsupported")

    def _tvmc(self, inputs, kind="TransitionViewModelCondition"):
        props = self.take(kind, optional=[650])
        op = props.get(650, 0)
        lck, lfield, _, ltrunc, lzero, lconst = self._cond_side(False)
        rck, rfield, rlit, rtrunc, rzero, _ = self._cond_side(True)
        if lck is not None and lck == rck \
                and lck in ("viewmodel", "artboard", "asset"):
            raise ValueError(f"TVMC {lck} comparison unsupported")
        shape = self._cond_shape(lck, rck)
        if shape == "false":
            return Cond("false")
        if shape in ("string", "viewmodel"):
            raise ValueError(f"TVMC {shape} comparison unsupported")
        if lconst is not None and rfield is None and not rzero:
            # const OP literal: both sides compile-time -> fold now
            cmp = {"==": lambda a, b: a == b, "!=": lambda a, b: a != b,
                   "<=": lambda a, b: a <= b, ">=": lambda a, b: a >= b,
                   "<": lambda a, b: a < b, ">": lambda a, b: a > b}
            sym = OPS.get(op)
            if sym is None or not isinstance(rlit, (int, float)):
                return Cond("false")
            return Cond("true" if cmp[sym](lconst, float(rlit))
                        else "false")
        return Cond("vm", op=op, field=lfield, right_field=rfield,
                    right_lit=rlit, right_kind=rck or "", shape=shape,
                    ltrunc=ltrunc, rtrunc=rtrunc, lzero=lzero, rzero=rzero,
                    lconst=lconst)

    def _input_cond(self, inputs):
        kind = self.peek()
        if kind == "TransitionBoolCondition":
            props = self.take(kind, optional=[155, 156])
            inp = self._input_index(inputs, props.get(155, 0))
            if inp.kind != "bool":
                raise ValueError(f"bool condition on {inp.kind} input")
            return Cond("input-bool", input=inp, op=props.get(156, 0))
        if kind == "TransitionNumberCondition":
            props = self.take(kind, optional=[155, 156, 157])
            inp = self._input_index(inputs, props.get(155, 0))
            if inp.kind != "number":
                raise ValueError(f"number condition on {inp.kind} input")
            # opValue defaults to equal(0) when the key is absent
            # (TransitionValueConditionBase::m_OpValue = 0)
            return Cond("input-number", input=inp, op=props.get(156, 0),
                        value=props.get(157, 0.0))
        if kind == "TransitionTriggerCondition":
            props = self.take(kind, optional=[155])
            inp = self._input_index(inputs, props.get(155, 0))
            if inp.kind != "trigger":
                raise ValueError(f"trigger condition on {inp.kind} input")
            return Cond("input-trigger", input=inp)
        raise ValueError(f"unsupported condition {kind}")

    # -- actions ------------------------------------------------------------

    def _lvc(self, inputs, parent_kind):
        bk = self.peek()
        if bk not in BINDABLE_KIND:
            raise ValueError(f"listener bindable {bk} unsupported")
        bkind = BINDABLE_KIND[bk]
        vkey = BINDABLE_VALUE.get(bkind, -1)
        bprops = self.take(bk, optional=_BINDABLE_KEYS)
        field = self._dbc_field(expect_source=True)
        lprops = self.take("ListenerViewModelChange", optional=[980, 453, 454])
        if lprops.get(453, 0):
            raise ValueError("ListenerViewModelChange inputValue unsupported")
        flags = lprops.get(980)
        if flags is None or flags & ~7:
            raise ValueError(f"ListenerViewModelChange flags {flags} unsupported")
        want = 2 if parent_kind == "state" else 1
        if (flags >> 1) & 3 != want:
            raise ValueError(f"ListenerViewModelChange parentKind mismatch {flags}")
        occurs = "end" if flags & 1 else "start"
        if bkind == "trigger" or field.kind == "trigger":
            if bkind != "trigger" or field.kind != "trigger":
                raise ValueError("trigger write kind mismatch")
            return occurs, Write("vm-fire", field=field)
        if bkind not in BINDABLE_COMPAT or field.kind not in BINDABLE_COMPAT[bkind]:
            raise ValueError(f"write kind mismatch {bkind} -> {field.kind}")
        lit = bprops.get(vkey) if vkey else None
        if lit is None:
            raise ValueError(f"{bk} write without value")
        return occurs, Write("vm", field=field, expr=_lit(field.kind, lit))

    def _input_write(self, inputs, parent_kind):
        kind = self.peek()
        if kind not in LISTENER_INPUT:
            raise ValueError(f"listener action {kind} unsupported")
        ikind, vkey = LISTENER_INPUT[kind]
        props = self.take(kind, optional=[980, 227, 228, 229, 400])
        flags = props.get(980)
        if flags is None or flags & ~7:
            raise ValueError(f"{kind} flags {flags} unsupported")
        want = 2 if parent_kind == "state" else 1
        if (flags >> 1) & 3 != want:
            raise ValueError(f"{kind} parentKind mismatch flags {flags}")
        occurs = "end" if flags & 1 else "start"
        inp = self._input_index(inputs, props.get(227, 0))
        if inp.kind != ikind:
            raise ValueError(f"{kind} on {inp.kind} input")
        if props.get(400, kEmptyId) != kEmptyId:
            raise ValueError(f"{kind} nested input override unsupported")
        if ikind == "trigger":
            return occurs, Write("input-fire", column=f"in@{inp.index}")
        return occurs, Write("input", column=f"in@{inp.index}",
                             expr=_lit(ikind, props.get(vkey)))

    def _fire_trigger(self, inputs, parent_kind):
        props = self.take("StateMachineFireTrigger", optional=[871, 393, 980])
        path = props.get(871)
        if path is None:
            raise ValueError("StateMachineFireTrigger without pathIds")
        field = _resolve_field(self.model, path)
        if field.kind != "trigger":
            raise ValueError(f"fire trigger on {field.kind} field")
        occurs_v = props.get(393, 0)
        if 980 in props:
            occurs_v = props[980] & 1
        occurs = "end" if occurs_v else "start"
        return occurs, Write("vm-fire", field=field)

    def _action(self, parent_kind, inputs):
        kind = self.peek()
        if kind in BINDABLE_KIND:
            return self._lvc(inputs, parent_kind)
        if kind in LISTENER_INPUT:
            return self._input_write(inputs, parent_kind)
        if kind == "StateMachineFireTrigger":
            return self._fire_trigger(inputs, parent_kind)
        raise ValueError(f"unsupported {parent_kind} action {kind}")

    def _action_parent_kind(self):
        """ParentKind bits (980 flags >> 1) of the upcoming action group,
        read without consuming. Action objects carry no parent links, so a
        state-owned set can sit inside a transition's child run — the flags
        are the only disambiguator. Returns 1 (transition), 2 (state), or
        None when the group shape is unrecognized (the parser will raise)."""
        i = self.index
        kind = self.objects[i].get("type_name")
        flags_obj = None
        if kind in LISTENER_INPUT:
            flags_obj = self.objects[i]
        elif kind in BINDABLE_KIND:
            j = i + 1
            if j < len(self.objects) \
                    and self.objects[j].get("type_name") == "DataBindContext":
                j += 1
            if j < len(self.objects) \
                    and self.objects[j].get("type_name") \
                    == "ListenerViewModelChange":
                flags_obj = self.objects[j]
        if flags_obj is None:
            return None
        flags = fields(flags_obj).get(980)
        return None if flags is None else (flags >> 1) & 3

    def _edge(self, inputs, uid):
        props = self.take("StateTransition",
                          optional=[151, 152, 158, 160, 349, 350, 537])
        flags = props.get(152, 0)
        if flags & T_DISABLED:
            self._skip_edge_children()
            return None
        if flags & (T_DURATION_PCT | T_EARLY | T_UNSUPPORTED):
            raise ValueError(f"transition flags {flags} unsupported")
        duration = float(props.get(158, 0.0))
        # conditions and action sets interleave freely inside a transition's
        # child run; a state-owned action set ends the run for this edge
        conds, sets = [], []
        while True:
            kind = self.peek()
            if kind in TRANSITION_INPUT_COND or kind in TVM_CONDS:
                if kind in TVM_CONDS:
                    conds.append(self._tvmc(inputs, kind))
                else:
                    conds.append(self._input_cond(inputs))
            elif kind in BINDABLE_KIND or kind in LISTENER_INPUT \
                    or kind == "StateMachineFireTrigger":
                if self._action_parent_kind() == 2:
                    break
                occurs, write = self._action("transition", inputs)
                sets.append(ActionSet(occurs, [write]))
            else:
                break
        return DynEdge(props.get(151, -1), duration, conds, sets, uid)

    def _skip_edge_children(self):
        while self.peek() in TRANSITION_INPUT_COND \
                or self.peek() in TVM_CONDS \
                or self.peek() in BINDABLE_KIND or self.peek() in LISTENER_INPUT \
                or self.peek() == "StateMachineFireTrigger":
            kind = self.peek()
            if (kind in BINDABLE_KIND or kind in LISTENER_INPUT
                    or kind == "StateMachineFireTrigger") \
                    and self._action_parent_kind() == 2:
                break  # state-owned action set: not this edge's child
            if kind in BINDABLE_KIND:
                self.take(kind, optional=_BINDABLE_KEYS)
                self.take("DataBindContext",
                          optional=[586, 587, 588, 660, 243, 37])
                self.take("ListenerViewModelChange", optional=[980, 453, 454])
            elif kind in LISTENER_INPUT:
                self.take(kind, optional=[980, 227, 228, 229, 400])
            elif kind == "StateMachineFireTrigger":
                self.take(kind, optional=[871, 393, 980])
            elif kind in TVM_CONDS:
                self.take(kind, optional=[650])
                # tolerant skip: bindable groups, DBCs, comparators, separators
                while self.peek() in BINDABLE_KIND or self.peek() == "DataBindContext" \
                        or self.peek() == "TransitionPropertyViewModelComparator" \
                        or self.peek() in VALUE_COMPARATORS \
                        or self.peek() in ("TransitionPropertyArtboardComparator",
                                           "TransitionPropertyComponentComparator",
                                           "TransitionSelfComparator",
                                           "TransitionPropertyComparator"):
                    k2 = self.peek()
                    if k2 in BINDABLE_KIND:
                        self.take(k2, optional=_BINDABLE_KEYS)
                        self.take("DataBindContext",
                                  optional=[586, 587, 588, 660, 243, 37])
                    elif k2 == "DataBindContext":
                        self.take(k2, optional=[586, 587, 588, 660, 243, 37])
                    elif k2 in VALUE_COMPARATORS:
                        self.take(k2, optional=_COMPARATOR_KEYS)
                    else:
                        self.take(k2, optional=[677, 977, 978])
            else:
                self.take(kind, optional=[155, 156, 157])

    def skip(self, board):
        """Consume a scene subtree, harvesting nested-artboard placements
        found at any depth (e.g. inside layout components)."""
        index = self.index
        self.consume(index)
        slot = self.objects[index].get("slot", -1)
        placements = []
        while slot >= 0 and self.index < len(self.objects) \
                and self.descendant_of(self.index, slot):
            kind = self.peek()
            if kind in self.nested_types:
                placement = self.nested(board)
                if placement is not None:
                    placements.append(placement)
            elif kind == NESTED_STATE_MACHINE:
                raise ValueError(
                    f"{board}: nested state machine without placement wrapper")
            else:
                self.consume(self.index)
        return placements

    # -- nested -------------------------------------------------------------

    def nested(self, board):
        index = self.index
        props = self.take(self.peek(),
                          optional=[4, 5, 13, 14, 15, 16, 17, 18, 129, 197,
                                    538, 582, 895, 907, 908, 1014])
        slot = self.objects[index].get("slot", -1)
        if slot >= 0:
            self.register(slot, index)
        seeds = []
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
                nseeds = {}
                while self.index < len(self.objects) and nslot >= 0 \
                        and self.descendant_of(self.index, nslot):
                    nk = self.peek()
                    if nk in NESTED_INPUT_TYPES:
                        ikind, vkey = NESTED_INPUT_TYPES[nk]
                        if ikind == "trigger":
                            raise ValueError(
                                f"{board}: NestedTrigger seed semantics unverified")
                        np = self.take(nk, optional=[4, 5, 237, 238, 239, 401])
                        iid = np.get(237)
                        if iid is None:
                            raise ValueError(f"{board}: {nk} without inputId")
                        nseeds[iid] = (ikind, np.get(vkey))
                    else:
                        raise ValueError(f"{board}: {nk} inside nested state machine")
                seeds.append(nseeds)
            elif kind in (NESTED_ARTBOARD, "NestedArtboardLeaf", "NestedArtboardLayout"):
                raise ValueError(f"{board}: {kind} inside nested artboard {index}")
            else:
                self.consume(self.index)
        if not machines:
            return None
        if not isinstance(props.get(197), int):
            raise ValueError(f"{board}: nested artboard {index} has no target")
        if props.get(582) or props.get(1014) or props.get(895):
            raise ValueError(f"{board}: data-bound, stateful or paused nested artboard {index}")
        if props.get(907, 1.0) != 1.0 or props.get(908, 0.0) != 0.0:
            raise ValueError(f"{board}: retimed nested artboard {index}")
        return DynPlacement(props[197], machines, tuple(seeds))


@dataclass(frozen=True)
class DynPlacement(Placement):
    seeds: tuple = ()


# ---------------------------------------------------------------------------
# detection
# ---------------------------------------------------------------------------

_STATIC_VM_KINDS = {"bool", "trigger"}
_DYNAMIC_TYPES = set(INPUT_TYPES) | set(LISTENER_INPUT) \
    | {"StateMachineFireTrigger", "TransitionBoolCondition",
       "TransitionNumberCondition", "TransitionTriggerCondition",
       "ListenerViewModelChange", "StateMachineListener",
       "StateMachineListenerSingle", "StateMachineFireEvent",
       "TransitionFocusCondition", "DataBindPath"} \
    | TVM_CONDS \
    | set(NESTED_INPUT_TYPES) \
    | {t for t, k in VM_PROP_KIND.items() if k not in _STATIC_VM_KINDS} \
    | {t for t, (k, _) in VM_INST.items() if k not in _STATIC_VM_KINDS} \
    | {t for t, k in BINDABLE_KIND.items() if k not in _STATIC_VM_KINDS}
_DYNAMIC_PREFIXES = ("Listener", "FocusAction", "Blend",
                     "ScriptedListener", "ScriptInput",
                     "StateMachineListener")
# editor round-trip metadata: never runtime semantics, safe to skip anywhere
_TOPLEVEL_SKIP = {"KeyedObject", "KeyedProperty"}


def is_dynamic(decoded):
    for obj in decoded["objects"]:
        t = obj.get("type_name")
        if t in _DYNAMIC_TYPES or (t and t.startswith(_DYNAMIC_PREFIXES)):
            return True
        if t == "DataBindContext" and fields(obj).get(586) in (296, 273):
            return True
    return False


# ---------------------------------------------------------------------------
# column helpers — flat = per-file machine instance index
# ---------------------------------------------------------------------------

def incol(m, i):
    return f"in{m.flat}_{i}"


def iucol(m, i):
    return f"iu{m.flat}_{i}"


def umcol(m, j):
    return f"um{m.flat}_{j}"


def bscol(m):
    return f"bs{m.flat}"


def sccol(m):
    return f"sc{m.flat}"


MIX = """
~tor mix-phase { phase: f64, ms: f64, duration: f64 } -> f64
~proc mix-phase|zig {
    if (!(ms >= 0)) @panic("expected nonnegative milliseconds");
    const seconds = @as(f32, @floatCast(ms)) / 1000.0;
    const length = @as(f32, @floatCast(duration)) / 1000.0;
    return @min(1.0, @as(f32, @floatCast(phase)) + seconds / length);
}

~tor dyn-round { v: f64 } -> i64
~proc dyn-round|zig {
    return @intFromFloat(@round(v));
}

~tor dyn-i2f { v: i64 } -> f64
~proc dyn-i2f|zig {
    return @floatFromInt(v);
}

~tor dyn-trunc { v: f64 } -> i64
~proc dyn-trunc|zig {
    return @intFromFloat(@trunc(v));
}
"""


def _field_expr(f, rrow, mpath, m, trunc, pends):
    if f.kind == "trigger":
        # pend flags are bound as parameters by the pass wrapper — calls
        # are not expressions in Koru
        return pends[f.seq]
    col = f"{rrow}.{f.column}"
    if trunc:
        return f"dyn-i2f(dyn-trunc({col}))"
    return col


def _zero_expr(shape):
    return "0.0" if shape == "number" else "0"


def _lit_expr(ck, lit, shape):
    if ck == "nd" or shape == "number":
        return repr(float(lit if lit is not None else 0.0))
    if ck == "bool":
        return "1" if lit else "0"
    return str(int(lit or 0))


def cond_expr(c, srow, rrow, mpath, m, pends):
    if c.kind == "false":
        return "1 == 0"
    if c.kind == "true":
        return "1 == 1"
    if c.kind == "input-bool":
        col = f"{srow}.{incol(m, c.input.index)}"
        # (v && op==equal) || (!v && op==notEqual); ordering ops -> false
        if c.op == 0:
            return f"{col} == 1"
        if c.op == 1:
            return f"{col} == 0"
        return "1 == 0"
    if c.kind == "input-number":
        op = OPS.get(c.op)
        if op is None:
            return "1 == 0"
        return f"{srow}.{incol(m, c.input.index)} {op} {repr(float(c.value))}"
    if c.kind == "input-trigger":
        i = c.input.index
        return (f"{srow}.{incol(m, i)} == 1 and "
                f"{srow}.{iucol(m, i)} == 0")
    # vm condition: op validity is per comparison shape — ordering ops only
    # exist on numbers; bool/uint/color compare equal/notEqual only.
    if c.shape == "number":
        op = OPS.get(c.op)
    elif c.shape in ("bool", "uint", "color"):
        op = "==" if c.op == 0 else "!=" if c.op == 1 else None
    else:
        op = None
    if op is None:
        return "1 == 0"
    if c.lconst is not None:
        lexpr = repr(c.lconst)
    else:
        lexpr = (_zero_expr(c.shape) if c.lzero or c.field is None
                 else _field_expr(c.field, rrow, mpath, m, c.ltrunc, pends))
    if c.right_field is not None:
        rexpr = _field_expr(c.right_field, rrow, mpath, m, c.rtrunc, pends)
    elif c.rzero:
        rexpr = _zero_expr(c.shape)
    else:
        rexpr = _lit_expr(c.right_kind, c.right_lit, c.shape)
    return f"{lexpr} {op} {rexpr}"


def _write_column(w, m):
    # 'in@{index}' -> concrete column for this machine instance
    if w.column.startswith("in@"):
        return incol(m, int(w.column[3:]))
    return w.column


def emit_write_steps(sets, occurs, srow, rrow, m, mpath, table):
    """Koru flow steps for all action sets matching `occurs`, in order."""
    steps = []
    pending_self = {}
    pending_root = {}

    def flush():
        nonlocal pending_self, pending_root
        if pending_self:
            inner = ", ".join(f"{srow}.{k}: {v}" for k, v in pending_self.items())
            steps.append(f"std/store:stored {{ {inner} }}")
            pending_self = {}
        if pending_root:
            inner = ", ".join(f"{rrow}.{k}: {v}" for k, v in pending_root.items())
            steps.append(f"std/store:stored {{ {inner} }}")
            pending_root = {}

    for aset in sets:
        if aset.occurs != occurs:
            continue
        for w in aset.writes:
            if w.kind == "vm":
                pending_root[w.field.column] = w.expr
                pending_root["chg"] = f"{rrow}.chg + 1"
            elif w.kind == "vm-fire":
                pending_root[w.field.column] = f"{rrow}.chg + 1"
                pending_root["chg"] = f"{rrow}.chg + 1"
            elif w.kind == "input":
                pending_self[_write_column(w, m)] = w.expr
            elif w.kind == "input-fire":
                pending_self[_write_column(w, m)] = "1"
            else:
                raise ValueError(f"write kind {w.kind}")
    flush()
    return steps


def _sets_of_owner(owner, occurs):
    """All ActionSets with given occurs across an owner's set list."""
    return [s for s in owner if s.occurs == occurs]


# ---------------------------------------------------------------------------
# emit
# ---------------------------------------------------------------------------

def emit_dyn(decoded, capacity=64):
    model = build_vm(decoded)
    build_solos(decoded, model)
    finalize_solos(decoded, model)
    reader = DynReader(decoded, model)
    boards = []
    seen_artboard = False
    while reader.peek() != "EOF":
        if reader.peek() in _TOPLEVEL_SKIP:
            reader.index += 1
            continue
        if reader.peek() != "Artboard":
            if seen_artboard:
                raise ValueError(
                    f"unexpected top-level object {reader.peek()} "
                    f"after artboards")
            # file-global preamble: assets, backboard, view models
            reader.index += 1
            continue
        seen_artboard = True
        board = reader.board()
        if board.name in {b.name for b in boards}:
            raise ValueError(f"artboard collision: {board.name}")
        boards.append(board)
    if not boards:
        raise ValueError("no router artboards")
    targeted = set()
    for board in boards:
        for kid in board.kids:
            if not 0 <= kid.target < len(boards):
                raise ValueError(f"{board.name}: invalid nested target {kid.target}")
            targeted.add(kid.target)

    # tree per untargeted board; machines only exist under placements or a
    # board's own graph. Several roots may bear machines — each gets its own
    # create/take API over the shared vm row.
    roots = []

    def tree_node(board, path, ancestry, inst):
        if board.index in ancestry:
            raise ValueError(f"nested artboard cycle at {board.name}")
        ancestry = ancestry | {board.index}
        node = Node(path, board)
        count, seeds = inst if inst else (0, ())
        if count:
            if board.graph is None or board.graph[0] != "__dyn__":
                raise ValueError(f"{path}: machine instantiation without state machine")
            dm = board.graph[1]
            for j in range(count):
                m = Machine(f"{path}.m{j}", board, "", "", 0, -1, {}, {}, {})
                m.dyn = dm
                m.seeds = seeds[j] if j < len(seeds) else {}
                node.machines.append(m)
        used = {}
        for kid in board.kids:
            target = boards[kid.target]
            seen = used.get(target.name, 0) + 1
            used[target.name] = seen
            child = tree_node(target,
                              f"{path}.{target.name}" + (f"-{seen}" if seen > 1 else ""),
                              ancestry, (kid.machines, kid.seeds))
            node.children.append(child)
        return node

    for board in boards:
        if board.index in targeted:
            continue
        count = 1 if board.graph is not None and board.graph[0] == "__dyn__" else 0
        roots.append(tree_node(board, board.name, frozenset(),
                               (count, ({},) if count else ())))
    all_machines = []
    bearing = []
    for root in roots:
        ms = tree_machines(root)
        all_machines.extend(ms)
        if ms:
            bearing.append(root)
    if not all_machines:
        raise ValueError("dynamic file has no state machines")
    for flat, m in enumerate(all_machines):
        m.flat = flat
    return emit_tree_dyn(decoded, model, bearing, capacity)


def _schema_columns(machines, model):
    cols = ["state: i64", "duration: f64", "phase: f64", "finish: i64"]
    for m in machines:
        cols.append(f"kid{m.flat}: i64")
        for inp in m.dyn.inputs:
            cols.append(f"{incol(m, inp.index)}: {inp.vtype}")
            if inp.kind == "trigger":
                cols.append(f"{iucol(m, inp.index)}: i64")
        if m.dyn.reads_pending:
            cols.append(f"{bscol(m)}: i64")
            cols.append(f"{sccol(m)}: i64")
            for j in sorted(m.dyn.used_vmtriggers):
                cols.append(f"{umcol(m, j)}: i64")
    cols.append("chg: i64")
    for f in model.fields.values():
        cols.append(f"{f.column}: {f.vtype}")
    for s in model.solos:
        cols.append(f"{s.column}: i64")
    return cols


def _row_literal(m, model, machines, is_vm_row, kids, params):
    """All schema columns for an insert literal.

    params: {input_index: value-expr} for machine rows (spawn args).
    """
    d = {"state": "0", "duration": "0.0", "phase": "0.0", "finish": "-1"}
    if is_vm_row:
        for mm in machines:
            d[f"kid{mm.flat}"] = kids.get(mm.flat, "-1")
            for inp in mm.dyn.inputs:
                d[incol(mm, inp.index)] = "0"
                if inp.kind == "trigger":
                    d[iucol(mm, inp.index)] = "0"
            if mm.dyn.reads_pending:
                d[bscol(mm)] = "0"
                d[sccol(mm)] = "0"
                for j in mm.dyn.used_vmtriggers:
                    d[umcol(mm, j)] = "0"
    else:
        d["state"] = str(next(s.index for s in m.dyn.states if s.kind == "entry"))
        for mm in machines:
            for i2, inp2 in enumerate(mm.dyn.inputs):
                d[incol(mm, i2)] = (params.get(i2, inp2.default)
                                    if mm is m else "0")
                if inp2.kind == "trigger":
                    d[iucol(mm, i2)] = "0"
            if mm.dyn.reads_pending:
                d[bscol(mm)] = "0"
                d[sccol(mm)] = "0"
                for j in mm.dyn.used_vmtriggers:
                    d[umcol(mm, j)] = "0"
        for other in machines:
            d[f"kid{other.flat}"] = "-1"
    d["chg"] = "0"
    for f in model.fields.values():
        d[f.column] = f.initial
    for s in model.solos:
        # sd stores the active child index (member space, getActiveChildIndex)
        d[s.column] = str(s.initial_member)
    return d


def _insert(table, d):
    inner = ", ".join(f"{k}: {v}" for k, v in d.items())
    return f"std/store:insert({table}) {{ {inner} }}"


def emit_machine_tors(m, dm, model, table, machines, parts):
    mpath = m.path
    srow = f"{table}[instance]"
    rrow = f"{table}[root]"
    params = ", ".join(f"v{i}: {inp.vtype}" for i, inp in enumerate(dm.inputs))
    spawn_sig = f"{{{params}}}" if params else "{}"
    param_map = {i: f"v{i}" for i in range(len(dm.inputs))}
    row = _row_literal(m, model, machines, False, {}, param_map)
    parts.append(f"""
// {m.board.name} / {dm.name} / {dm.layer} (instance {m.flat})
~tor {mpath}-spawn {spawn_sig} -> i64
~{mpath}-spawn = {_insert(table, row)}
    | row h -> h
""")
    # per-input setin tors: value type differs for number inputs
    for i, inp in enumerate(dm.inputs):
        vtype = "f64" if inp.kind == "number" else "i64"
        val = "value" if inp.kind != "trigger" else "1"
        parts.append(f"""~tor {mpath}-setin{i} {{ instance: i64, root: i64, value: {vtype} }}
~{mpath}-setin{i} = std/store:stored {{ {srow}.{incol(m, i)}: {val} }}
""")
    # pend helpers for used VM trigger fields
    for j in sorted(dm.used_vmtriggers):
        parts.append(f"""~tor {mpath}-pend{j} {{ instance: i64, root: i64 }} -> i64
~{mpath}-pend{j} = if({rrow}.vm{j} > {srow}.{bscol(m)} and {srow}.{umcol(m, j)} == 0)
    | then -> 1
    | else -> 0
""")

    # ---- action set tors ----
    act_names = {}   # (owner_kind, owner_id, occurs) -> tor name

    def act_name(owner_desc, occurs):
        return f"{mpath}-act{owner_desc}-{occurs}"

    def emit_act(owner_desc, sets, occurs):
        name = act_name(owner_desc, occurs)
        steps = emit_write_steps(sets, occurs, srow, rrow, m, mpath, table)
        if not steps:
            return None
        body = "\n    |> ".join(steps)
        parts.append(f"""~tor {name} {{ instance: i64, root: i64 }}
~{name} = {body}
""")
        act_names[(owner_desc, occurs)] = name
        return name

    # collect all action sets: state sets + edge sets
    state_acts = {}   # state index -> {'start': name|None, 'end': name|None}
    edge_acts = {}    # edge uid -> {'start':..., 'end':...}
    edge_finish = {}  # uid -> bool has end acts
    for st in dm.states:
        for occ in ("start", "end"):
            name = emit_act(f"s{st.index}", st.sets, occ)
            if name:
                state_acts.setdefault(st.index, {})[occ] = name
    for st in dm.states:
        for e in st.edges:
            has_end = False
            for occ in ("start", "end"):
                name = emit_act(f"e{e.uid}", e.sets, occ)
                if name:
                    edge_acts.setdefault(e.uid, {})[occ] = name
                    if occ == "end":
                        has_end = True
            edge_finish[e.uid] = has_end

    # ---- take tors ----
    # consume marks for an edge's conditions
    def consumes(e):
        marks = {}
        for c in e.conds:
            if c.kind == "input-trigger":
                marks[iucol(m, c.input.index)] = "1"
            elif c.kind == "vm":
                for fld in (c.field, c.right_field):
                    if fld is not None and fld.kind == "trigger":
                        marks[umcol(m, fld.seq)] = "1"
        return marks

    def take_body(e, old_state):
        marks = consumes(e)
        finish = e.uid if edge_finish.get(e.uid) else -1
        stored = {"state": str(e.target), "duration": f"{e.duration}",
                  "phase": "0.0", "finish": str(finish), **marks}
        steps = [f"std/store:stored {{ {', '.join(f'{srow}.{k}: {v}' for k, v in stored.items())} }}"]
        # old-state end acts
        if old_state is not None:
            nm = state_acts.get(old_state, {}).get("end")
            if nm:
                steps.append(f"{nm}(instance, root)")
        # new-state start acts
        nm = state_acts.get(e.target, {}).get("start")
        if nm:
            steps.append(f"{nm}(instance, root)")
        # edge start acts
        nm = edge_acts.get(e.uid, {}).get("start")
        if nm:
            steps.append(f"{nm}(instance, root)")
        if e.duration == 0:
            nm = edge_acts.get(e.uid, {}).get("end")
            if nm:
                steps.append(f"{nm}(instance, root)")
            steps.append(f"{mpath}-pass(instance, root): r -> r")
            return "\n    |> ".join(steps) + "\n"
        return "\n    |> ".join(steps) + ": _ -> 1\n"

    any_edges = dm.states[dm.any_state].edges if dm.any_state >= 0 else []
    # variants: only (edge, source-state-with-end-acts) pairs that can occur
    any_edge_uids = {e.uid for e in any_edges}
    sources = {}
    for st in dm.states:
        for e in st.edges:
            sources.setdefault(e.uid, set()).add(st.index)
    for uid in any_edge_uids:
        sources[uid] = {s.index for s in dm.states if s.kind not in ("any", "exit")}
    end_states = {s.index for s, acts in state_acts.items() if "end" in acts}
    for uid in sorted(sources):
        edge_obj = next(e for s in dm.states for e in s.edges if e.uid == uid)
        parts.append(f"""~tor {mpath}-take{uid} {{ instance: i64, root: i64 }} -> i64
~{mpath}-take{uid} = {take_body(edge_obj, None)}""")
        for s in sorted(sources[uid] & end_states):
            parts.append(f"""~tor {mpath}-take{s}-{uid} {{ instance: i64, root: i64 }} -> i64
~{mpath}-take{s}-{uid} = {take_body(edge_obj, s)}""")

    # ---- pass chains ----
    def edge_test(e, pends):
        # rive canChangeState: a transition to the layer's current state
        # is skipped — this is what keeps always-true any-state edges
        # (e.g. `ready == false -> idle`) from self-looping forever.
        tests = [f"{srow}.state != {e.target}"] if e.target >= 0 else []
        if e.conds:
            tests.extend(cond_expr(c, srow, rrow, mpath, m, pends)
                         for c in e.conds)
        return " and ".join(tests) if tests else "1 == 1"

    def take_call(e, from_state):
        if from_state is not None and from_state in end_states:
            return f"{mpath}-take{from_state}-{e.uid}(instance, root)"
        return f"{mpath}-take{e.uid}(instance, root)"

    def pass_state_chain(edges, from_state, pends):
        expr = "-> 0"
        for e in reversed(edges):
            call = take_call(e, from_state)
            body = f"|> {call}: r -> r"
            expr = branch(edge_test(e, pends), body, expr)
        return expr

    def edge_triggers(edges):
        seqs = set()
        for e in edges:
            for c in e.conds:
                if c.kind == "vm":
                    for fld in (c.field, c.right_field):
                        if fld is not None and fld.kind == "trigger":
                            seqs.add(fld.seq)
        return seqs

    parts.append(f"""~tor {mpath}-pass {{ instance: i64, root: i64 }} -> i64
~{mpath}-pass = {mpath}-passstate(instance, root)
""")

    # passstate: dispatch current state -> pass{s}; every real state tries
    # any-state edges first, then its own (rive findAllowedTransition order)
    dispatch = "-> 0"
    real_states = [s for s in dm.states
                   if s.kind not in ("any", "exit")]
    for s in reversed(real_states):
        if not s.edges and not any_edges:
            continue
        dispatch = branch(f"{srow}.state == {s.index}",
                          f"|> {mpath}-pass{s.index}(instance, root)", dispatch)
    parts.append(f"""~tor {mpath}-passstate {{ instance: i64, root: i64 }} -> i64
~{mpath}-passstate = {dispatch.removeprefix('|> ')}
""")

    for s in real_states:
        edges = list(any_edges) + list(s.edges)
        if not edges:
            continue
        seqs = sorted(edge_triggers(edges))
        pends = {j: f"pd{j}" for j in seqs}
        chain = pass_state_chain(edges, s.index, pends)
        if seqs:
            # pend flags must be bound before the if-chain — Koru calls are
            # not expressions, so the chain moves to a helper tor
            binds = "\n    |> ".join(
                f"{mpath}-pend{j}(instance, root): pd{j}" for j in seqs)
            params = ", ".join(f"pd{j}: i64" for j in seqs)
            args = ", ".join(f"pd{j}" for j in seqs)
            parts.append(f"""~tor {mpath}-pass{s.index} {{ instance: i64, root: i64 }} -> i64
~{mpath}-pass{s.index} = {binds}
    |> {mpath}-pass{s.index}x(instance, root, {args})
~tor {mpath}-pass{s.index}x {{ instance: i64, root: i64, {params} }} -> i64
~{mpath}-pass{s.index}x = {chain.removeprefix('|> ')}
""")
        else:
            parts.append(f"""~tor {mpath}-pass{s.index} {{ instance: i64, root: i64 }} -> i64
~{mpath}-pass{s.index} = {chain.removeprefix('|> ')}
""")

    # ---- settle / step / tick / pose ----
    frame_start = ""
    frame_end_parts = []
    if dm.reads_pending:
        marks = ", ".join(f"{srow}.{umcol(m, j)}: 0" for j in sorted(dm.used_vmtriggers))
        frame_start = (f"std/store:stored {{ {srow}.{bscol(m)}: {srow}.{sccol(m)}"
                       + (f", {marks}" if marks else "") + " }\n    |> ")
    end_cols = {}
    if dm.reads_pending:
        end_cols[sccol(m)] = f"{rrow}.chg"
    for inp in dm.inputs:
        if inp.kind == "trigger":
            end_cols[incol(m, inp.index)] = "0"
            end_cols[iucol(m, inp.index)] = "0"
    if end_cols:
        inner = ", ".join(f"{srow}.{k}: {v}" for k, v in end_cols.items())
        frame_end_parts.append(f"std/store:stored {{ {inner} }}")
    frame_end = "\n    |> ".join(frame_end_parts)
    if frame_end:
        frame_end = "\n    |> " + frame_end

    # blend completion: end-acts fire while finish still names the edge,
    # then duration/finish clear. A finish-dispatch chain like passstate —
    # `| then` must carry its first `|>` on the same line or the branch
    # parses empty and the writes escape into the outer branch.
    clear = f"std/store:stored {{ {srow}.duration: 0.0, {srow}.finish: -1 }}"
    expr = clear
    for uid in reversed([u for u in sorted(edge_acts) if "end" in edge_acts[u]]):
        nested = expr.replace("\n", "\n    ")
        expr = (f"if({srow}.finish == {uid})\n"
                f"    | then |> {edge_acts[uid]['end']}(instance, root)\n"
                f"        |> {clear}\n"
                f"    | else |> {nested}")

    parts.append(f"""
~tor {mpath}-complete {{ instance: i64, root: i64 }}
~{mpath}-complete = {expr}

~tor {mpath}-tick {{ instance: i64, root: i64, ms: f64 }}
~{mpath}-tick = if({srow}.duration > 0.0)
    | then |> mix-phase(phase: {srow}.phase, ms, duration: {srow}.duration): p
        |> std/store:stored {{ {srow}.phase: p }}
        |> if(p >= 1.0)
            | then |> {mpath}-complete(instance, root)

~tor {mpath}-settle {{ instance: i64, root: i64 }}
~{mpath}-settle = if({srow}.duration == 0.0)
    | then |> {mpath}-pass(instance, root): _

~tor {mpath}-step {{ instance: i64, root: i64, ms: f64 }}
~{mpath}-step = {frame_start}{mpath}-tick(instance, root, ms)
    |> {mpath}-settle(instance, root){frame_end}
""")

    # pose
    pose = None
    for index, label in reversed(dm.poses.items()):
        cond = f"{srow}.state == {index}"
        value = f'-> "{label}"'
        pose = value if pose is None else branch(cond, value, pose)
    if pose is None:
        pose_body = '~%s-pose -> ""' % mpath
    else:
        pose = pose.removeprefix("|> ")
        pose_body = (f"~{mpath}-pose {pose}" if pose.startswith("-> ")
                     else f"~{mpath}-pose = {pose}")
    parts.append(f"""~tor {mpath}-pose {{ instance: i64 }} -> string
{pose_body}

~tor {mpath}-take {{ instance: i64 }}
~{mpath}-take = std/store:take({srow})
    | item gone |> _
""")
    return machines


def _spawn_call(m):
    dm = m.dyn
    seed_vals = []
    for i, inp in enumerate(dm.inputs):
        if i in m.seeds:
            skind, sval = m.seeds[i]
            if skind != inp.kind:
                raise ValueError(f"{m.path} input {i}: seed kind {skind} != {inp.kind}")
            seed_vals.append(_lit(inp.kind, sval))
        else:
            seed_vals.append(inp.default)
    return (f"{m.path}-spawn({', '.join(seed_vals)})" if seed_vals
            else f"{m.path}-spawn()")


def emit_tree_dyn(decoded, model, roots, capacity):
    machines = [m for root in roots for m in tree_machines(root)]
    table = "tree0"
    cols = _schema_columns(machines, model)
    names = ", ".join(root.board.name for root in roots)

    # solos sync/read through their owning ROOT's vm row — resolve each
    # bound solo's artboard to the root tree that contains it
    ab_ord = {}
    n = 0
    for i, o in enumerate(decoded["objects"]):
        if o.get("type_name") == "Artboard":
            ab_ord[i] = n
            n += 1
    ab_to_root = {}

    def _mark(node):
        ab_to_root[node.board.index] = node.board.name
        for c in node.children:
            _mark(c)

    for root in roots:
        _mark(root)
    for solo in model.solos:
        solo.root_name = ab_to_root.get(ab_ord.get(solo.owner_ab, -1), "")
        if not solo.root_name:
            raise ValueError(
                f"solo {solo.name}: owning artboard outside emitted roots")
    root_solos = {r.board.name: [s for s in model.solos
                                 if s.root_name == r.board.name]
                  for r in roots}
    ab_names = {}
    for i, o in enumerate(decoded["objects"]):
        if o.get("type_name") == "Artboard":
            for p in o["props"]:
                if p["key"] == 4 and isinstance(p["value"], dict) \
                        and "bytes" in p["value"]:
                    ab_names[i] = p["value"]["bytes"]
    board_solos = {}
    for s in model.solos:
        board_solos.setdefault(alias(ab_names.get(s.owner_ab, "")),
                               []).append(s)
    parts = [f"""
// dynamic tree ({names}), {len(machines)} machines, """
        f"""{len(model.fields)} vm fields, {len(model.solos)} solos
~std/store:new({table}, capacity: {capacity}) {{
    {', '.join(cols)}
}}
{MIX}"""]

    # machine tors
    for m in machines:
        emit_machine_tors(m, m.dyn, model, table, machines, parts)

    # ---- advance walk ----
    def walk(node, is_root):
        calls = [f"{m.path}-step(instance: {table}[root].kid{m.flat}, root, ms)"
                 for m in node.machines]
        calls += [f"{c.path}-advance(root, ms)" for c in node.children
                  if c.machines or c.children]
        # solo syncs run after all machine advances in this artboard's own
        # pass — matching oracle order (nested binds advance inside the
        # parent's component walk, own binds last). Each bind is its own
        # tor; to-vm (toSource) binds precede to-solo binds, matching
        # DataBindContainer::sortDataBinds' partition.
        binds = []
        for s in board_solos.get(node.board.name, ()):
            ordered = ([b for b in s.binds if b.direction == "to-vm"]
                       + [b for b in s.binds if b.direction != "to-vm"])
            binds += [(s, i, b) for i, b in enumerate(ordered)]
        calls += [f"dsync{s.seq}-{i}(root)" for s, i, _ in binds]
        if calls:
            body = "\n    |> ".join(calls)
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

    for root in roots:
        walk(root, True)

    # ---- solo sync tors ----
    # sd{j} holds the active child index (member space). to-solo number
    # binds run updateByIndex: out-of-range indices are a no-op, matching
    # rive's unclamped size_t cast. to-vm binds write getActiveChildIndex
    # back into a number field.
    rrow_t = f"{table}[root]"
    for solo in model.solos:
        ordered = ([b for b in solo.binds if b.direction == "to-vm"]
                   + [b for b in solo.binds if b.direction != "to-vm"])
        for i, bind in enumerate(ordered):
            f = bind.field
            if bind.direction == "to-vm":
                if f.vtype == "f64":
                    body = (f"dyn-i2f(v: {rrow_t}.{solo.column}): fv\n"
                            f"    |> std/store:stored {{ {rrow_t}.{f.column}: fv, "
                            f"{rrow_t}.chg: {rrow_t}.chg + 1 }}")
                else:
                    body = (f"std/store:stored {{ {rrow_t}.{f.column}: "
                            f"{rrow_t}.{solo.column}, "
                            f"{rrow_t}.chg: {rrow_t}.chg + 1 }}")
            else:
                if f.kind != "number":
                    raise ValueError(
                        f"solo {solo.name}: to-solo source kind {f.kind}")
                mc = len(solo.members)
                body = (f"dyn-round(v: {rrow_t}.{f.column}): r\n"
                        f"    |> if(r >= 0 and r < {mc})\n"
                        f"        | then |> std/store:stored {{ {rrow_t}.{solo.column}: r }}")
            parts.append(f"""~tor dsync{solo.seq}-{i} {{ root: i64 }}
~dsync{solo.seq}-{i} = {body}
""")

    # ---- public API: one create/take/store surface per machine-bearing root
    for root in roots:
        root_machines = tree_machines(root)
        board_name = root.board.name
        spawns = "\n    |> ".join(f"{_spawn_call(m)}: k{m.flat}"
                                  for m in root_machines)
        kid_inits = {m.flat: f"k{m.flat}" for m in root_machines}
        vmrow = _row_literal(None, model, machines, True, kid_inits, {})
        parts.append(f"""
// {board_name} activation — public instance is the shared vm row
~pub tor {board_name}.create {{}} -> i64
~{board_name}.create = {spawns}
    |> {_insert(table, vmrow)}
    | row h -> h

~pub tor {board_name}.take {{ instance: i64 }}
~{board_name}.take = {root.path}-take-kids(root: instance)
    |> std/store:take({table}[instance])
    | item gone |> _
""")

        # VM field public accessors
        for f in model.fields.values():
            fname = f"{board_name}.store.{f.api}"
            if f.kind == "trigger":
                parts.append(f"""~pub tor {fname} {{ instance: i64 }}
~{fname} = std/store:stored {{ {table}[instance].{f.column}: {table}[instance].chg + 1, {table}[instance].chg: {table}[instance].chg + 1 }}
""")
            elif f.vtype == "f64":
                parts.append(f"""~pub tor {fname} {{ instance: i64, value: f64 }}
~{fname} = std/store:stored {{ {table}[instance].{f.column}: value, {table}[instance].chg: {table}[instance].chg + 1 }}
""")
            else:
                parts.append(f"""~pub tor {fname} {{ instance: i64, value: i64 }}
~{fname} = std/store:stored {{ {table}[instance].{f.column}: value, {table}[instance].chg: {table}[instance].chg + 1 }}
""")
            # reader for oracle/debug
            ret = "f64" if f.vtype == "f64" else "i64"
            parts.append(f"""~pub tor {fname}.get {{ instance: i64 }} -> {ret}
~{fname}.get = if(1 == 1)
    | then -> {table}[instance].{f.column}
    | else -> 0
""")

        # input setters — each machine's setters live under its owning root
        for m in root_machines:
            for inp in m.dyn.inputs:
                vtype = "f64" if inp.kind == "number" else "i64"
                parts.append(f"""~pub tor {board_name}-in-{m.flat}-{inp.name} {{ instance: i64, value: {vtype} }}
~{board_name}-in-{m.flat}-{inp.name} = {m.path}-setin{inp.index}(instance: {table}[instance].kid{m.flat}, root: instance, value: value)
""")

        # solo reads: -solo = activeComponentId (acid), -solom = member index
        for solo in root_solos.get(board_name, ()):
            expr = "-> -1"
            for midx in sorted(solo.member_acid, reverse=True):
                acid = solo.member_acid[midx]
                if acid < 0:
                    continue
                expr = branch(f"{table}[instance].{solo.column} == {midx}",
                              f"-> {acid}", expr)
            expr = expr.removeprefix("|> ")
            solo_body = (f"~{board_name}-solo-{solo.seq} {expr}"
                         if expr.startswith("-> ")
                         else f"~{board_name}-solo-{solo.seq} = {expr}")
            parts.append(f"""~pub tor {board_name}-solo-{solo.seq} {{ instance: i64 }} -> i64
{solo_body}

~pub tor {board_name}-solom{solo.seq} {{ instance: i64 }} -> i64
~{board_name}-solom{solo.seq} = if(1 == 1)
    | then -> {table}[instance].{solo.column}
    | else -> 0
""")

        # hsm entry + per-machine pose
        first = root_machines[0]
        hsm_name = f"{board_name}.hsm.{first.dyn.name}"
        settles = "".join(f"\n    |> {root.path}-advance(root: instance, ms: 0.0)"
                          for _ in range(5))
        parts.append(f"""
~pub tor {hsm_name} {{ instance: i64, ms: f64 }} -> string
~{hsm_name} = {root.path}-advance(root: instance, ms){settles}
    |> {first.path}-pose(instance: {table}[instance].kid{first.flat})
""")
        for m in root_machines:
            parts.append(f"""~pub tor {board_name}-pose-{m.flat} {{ instance: i64 }} -> string
~{board_name}-pose-{m.flat} = {m.path}-pose(instance: {table}[instance].kid{m.flat})
""")

    return "~import std/store\n" + "".join(parts)


def generate(decoded, capacity=64, slots=None):
    if not is_dynamic(decoded):
        return _hsm_generate(decoded, capacity, slots)
    if slots is not None:
        raise ValueError("slots do not support dynamic machines")
    if capacity < 2:
        raise ValueError("activation handles require capacity >= 2")
    return emit_dyn(decoded, capacity)
