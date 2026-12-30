//! Shared continuation reference walker (`collectContRefs` family).
//!
//! One structured walk over a continuation subtree that yields every
//! ref-bearing slot — call args, when-clauses, produce exprs, branch-ctor
//! payloads, iterated expressions, grafted bodies — as tagged `Ref`s. Each
//! consumer selects which slot classes count via `View` and which positions
//! matter via `Ref.site`, then applies its own precision contract to the
//! payload (raw-text word scan, parsed-identifier walk, or a per-field
//! rule). This is the mention/use-detection half of capture analysis: the
//! scanners it replaced (`flatContsMentionName`, `continuationUsesBinding`,
//! `stepReferencesBinding`, `collectStepNameRefs`, the flow_checker twin)
//! disagreed on purpose — string literals, `{{}}` holes, kebab idents,
//! member/label positions — so the walker yields slots, never booleans.
//!
//! Home note: this file is pulled in by FILE-RELATIVE `@import` from
//! `ast.zig` — it belongs to the `ast` module, so every module that
//! registers `ast` (build.zig, koru_std/compiler.kz, the generated
//! backend builds) reaches it as `ast.capture_refs` with no wiring
//! changes, and `flow_checker` — which cannot file-import it beside
//! `emitter_helpers` (a file may belong to only one module) — reaches
//! the same decls through its existing `ast` import. Inside the file,
//! `@import("ast.zig")` resolves to the module's own root.

const std = @import("std");
const ast = @import("ast.zig");

/// Which slot classes the walk yields. Bits are coarse gates — enabling a
/// class yields every position in it; narrow to one position with
/// `Ref.site`. Traversal bits (`nested_bodies`, `skip_transformed`) control
/// descent, not yields.
pub const View = struct {
    /// `Continuation.condition`/`condition_expr`, `post_condition`, and the
    /// same pair on `conditional` / `conditional_block` nodes.
    when_clauses: bool = false,
    /// `Invocation.args` — `arg.value` text plus `arg.parsed_expression`.
    invocation_args: bool = false,
    /// Args on `label_with_invocation` / `label_jump` nodes.
    label_args: bool = false,
    /// `Invocation.inline_body` / `preamble_code` — transform-grafted Zig.
    grafted_bodies: bool = false,
    /// `.expression` node payloads — Koru expression text in body position.
    expr_nodes: bool = false,
    /// `.inline_code` node payloads — verbatim Zig text.
    inline_code: bool = false,
    /// `BranchConstructor.plain_value` and `.fields`.
    branch_ctors: bool = false,
    /// `foreach.iterable` and `switch_result.expression`.
    iterated_exprs: bool = false,
    /// `assignment.fields`.
    assignment_fields: bool = false,
    /// `Continuation.produce` and `NamedBranch.produce` — `DestructureField`
    /// `type_text` slots, which carry produce expressions (`i * 2`), not
    /// declared types. `destructure`/`return_destructure` stay excluded:
    /// their `type_text` is schema, never an evaluated expression.
    produce_exprs: bool = false,
    /// Descend into every nested body — `NamedBranch.body` continuations
    /// of `foreach`/`conditional`/`switch_result` arms and
    /// `conditional_block.nodes`. Equivalent to setting all four fine
    /// bits; subset consumers set those instead.
    nested_bodies: bool = false,
    /// Descend into `foreach` NamedBranch bodies only.
    foreach_bodies: bool = false,
    /// Descend into `conditional` NamedBranch bodies only.
    conditional_bodies: bool = false,
    /// Descend into `switch_result` NamedBranch bodies only.
    switch_result_bodies: bool = false,
    /// Descend into `conditional_block.nodes` only.
    conditional_block_nodes: bool = false,
    /// Skip continuations flagged `is_transformed_subtree` — synthesized
    /// grafts whose refs belong to the transform's own accounting.
    skip_transformed: bool = false,

    /// Every slot class and descent enabled — the widest consumer view.
    pub const all: View = .{
        .when_clauses = true,
        .invocation_args = true,
        .label_args = true,
        .grafted_bodies = true,
        .expr_nodes = true,
        .inline_code = true,
        .branch_ctors = true,
        .iterated_exprs = true,
        .assignment_fields = true,
        .produce_exprs = true,
        .nested_bodies = true,
        .skip_transformed = false,
    };
};

/// Which AST position produced a `Ref`. Positions, not representations —
/// the payload kind (`text` vs `expr`) distinguishes raw text from its
/// parsed twin under the same site.
pub const Site = enum(u8) {
    // when_clauses
    cont_when, // Continuation.condition + condition_expr
    cont_post_when, // Continuation.post_condition (produced-scope guard)
    conditional_when, // conditional.condition + condition_expr
    conditional_block_when, // conditional_block.condition + condition_expr
    // invocation_args / label_args
    invocation_arg, // Invocation Arg.value + parsed_expression
    label_with_invocation_arg,
    label_jump_arg,
    // grafted_bodies
    invocation_inline_body,
    invocation_preamble,
    // expr_nodes / inline_code
    expr_node,
    inline_code_node,
    // branch_ctors
    branch_ctor_plain,
    /// `BranchConstructor.branch_name` — yielded only for the bare
    /// `IDENT` spelling (`fields.len == 0`), where the name doubles as
    /// a value position; with fields present it is unambiguously a
    /// branch label.
    branch_ctor_name,
    branch_ctor_field,
    // iterated_exprs
    foreach_iterable,
    switch_result_expression,
    // assignment_fields
    /// `Assignment.target` — a bind-site name compared by equality,
    /// not expression text to scan.
    assignment_target,
    assignment_field,
    // produce_exprs
    produce_expr,
};

/// The value-bearing slots of one `ast.Field`, grouped so the consumer
/// picks under its own contract: `expression_str`/`default` are raw text,
/// `ty` is the declared type text, `expression` the parsed twin.
pub const FieldRefs = struct {
    expression_str: ?[]const u8 = null,
    default: ?[]const u8 = null,
    ty: []const u8,
    expression: ?*const ast.Expression = null,
};

pub const TextRef = struct {
    site: Site,
    text: []const u8,
};

pub const ExprRef = struct {
    site: Site,
    expr: *const ast.Expression,
};

pub const FieldRef = struct {
    site: Site,
    field: FieldRefs,
};

/// One yielded reference slot. `text` payloads are raw Koru expression
/// text — the consumer applies its own identifier scan (`flatTextMentionsName`,
/// `containsIdentifier`, `scanArmRefs`, …). `expr` payloads are parsed
/// `ast.Expression` trees — walk them with `walkExprRefs` or inspect
/// directly. `field` payloads group an `ast.Field`'s ref-bearing slots.
pub const Ref = union(enum) {
    text: TextRef,
    expr: ExprRef,
    field: FieldRef,
};

fn fieldRefs(f: *const ast.Field) FieldRefs {
    return .{
        .expression_str = f.expression_str,
        .default = f.default,
        .ty = f.type,
        .expression = f.expression,
    };
}

fn yieldArg(
    arg: *const ast.Arg,
    site: Site,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    if (visit(context, .{ .text = .{ .site = site, .text = arg.value } })) return true;
    if (arg.parsed_expression) |e| {
        if (visit(context, .{ .expr = .{ .site = site, .expr = e } })) return true;
    }
    return false;
}

fn walkNamedBranch(
    nb: *const ast.NamedBranch,
    view: View,
    descend_bodies: bool,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    if (view.produce_exprs) {
        for (nb.produce) |pf| {
            if (pf.type_text) |t| {
                if (visit(context, .{ .text = .{ .site = .produce_expr, .text = t } })) return true;
            }
        }
    }
    if (descend_bodies) {
        return walkConts(nb.body, view, context, visit);
    }
    return false;
}

/// The `.branch_constructor` slot walk, shared by `walkNode` and the
/// branch-ctor-level entry below. `branch_ctor_name` is yielded only for
/// the bare `IDENT` spelling (`fields.len == 0`), where the name doubles
/// as a value position.
fn walkBranchCtor(
    bc: *const ast.BranchConstructor,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    if (bc.fields.len == 0) {
        if (visit(context, .{ .text = .{ .site = .branch_ctor_name, .text = bc.branch_name } })) return true;
    }
    if (bc.plain_value) |pv| {
        if (visit(context, .{ .text = .{ .site = .branch_ctor_plain, .text = pv } })) return true;
    }
    for (bc.fields) |*f| {
        if (visit(context, .{ .field = .{ .site = .branch_ctor_field, .field = fieldRefs(f) } })) return true;
    }
    return false;
}

fn walkNode(
    node: *const ast.Node,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    switch (node.*) {
        .invocation => |*inv| {
            if (view.invocation_args) {
                for (inv.args) |*arg| {
                    if (yieldArg(arg, .invocation_arg, context, visit)) return true;
                }
            }
            if (view.grafted_bodies) {
                if (inv.inline_body) |ib| {
                    if (visit(context, .{ .text = .{ .site = .invocation_inline_body, .text = ib } })) return true;
                }
                if (inv.preamble_code) |pc| {
                    if (visit(context, .{ .text = .{ .site = .invocation_preamble, .text = pc } })) return true;
                }
            }
        },
        .label_with_invocation => |*lwi| {
            if (view.label_args) {
                for (lwi.invocation.args) |*arg| {
                    if (yieldArg(arg, .label_with_invocation_arg, context, visit)) return true;
                }
            }
        },
        .label_jump => |*lj| {
            if (view.label_args) {
                for (lj.args) |*arg| {
                    if (yieldArg(arg, .label_jump_arg, context, visit)) return true;
                }
            }
        },
        .branch_constructor => |*bc| {
            if (view.branch_ctors and walkBranchCtor(bc, context, visit)) return true;
        },
        .conditional_block => |*cb| {
            if (view.when_clauses) {
                if (cb.condition) |c| {
                    if (visit(context, .{ .text = .{ .site = .conditional_block_when, .text = c } })) return true;
                }
                if (cb.condition_expr) |e| {
                    if (visit(context, .{ .expr = .{ .site = .conditional_block_when, .expr = e } })) return true;
                }
            }
            if (view.nested_bodies or view.conditional_block_nodes) {
                for (cb.nodes) |*n| {
                    if (walkNode(n, view, context, visit)) return true;
                }
            }
        },
        .inline_code => |code| {
            if (view.inline_code) {
                if (visit(context, .{ .text = .{ .site = .inline_code_node, .text = code } })) return true;
            }
        },
        .expression => |code| {
            if (view.expr_nodes) {
                if (visit(context, .{ .text = .{ .site = .expr_node, .text = code } })) return true;
            }
        },
        .foreach => |*fe| {
            const descend = view.nested_bodies or view.foreach_bodies;
            if (view.iterated_exprs) {
                if (visit(context, .{ .text = .{ .site = .foreach_iterable, .text = fe.iterable } })) return true;
            }
            if (view.produce_exprs or descend) {
                for (fe.branches) |*nb| {
                    if (walkNamedBranch(nb, view, descend, context, visit)) return true;
                }
            }
        },
        .conditional => |*cond| {
            const descend = view.nested_bodies or view.conditional_bodies;
            if (view.when_clauses) {
                if (visit(context, .{ .text = .{ .site = .conditional_when, .text = cond.condition } })) return true;
                if (cond.condition_expr) |e| {
                    if (visit(context, .{ .expr = .{ .site = .conditional_when, .expr = e } })) return true;
                }
            }
            if (view.produce_exprs or descend) {
                for (cond.branches) |*nb| {
                    if (walkNamedBranch(nb, view, descend, context, visit)) return true;
                }
            }
        },
        .switch_result => |*sr| {
            const descend = view.nested_bodies or view.switch_result_bodies;
            if (view.iterated_exprs) {
                if (visit(context, .{ .text = .{ .site = .switch_result_expression, .text = sr.expression } })) return true;
            }
            if (view.produce_exprs or descend) {
                for (sr.branches) |*nb| {
                    if (walkNamedBranch(nb, view, descend, context, visit)) return true;
                }
            }
        },
        .assignment => |*asgn| {
            if (view.assignment_fields) {
                if (visit(context, .{ .text = .{ .site = .assignment_target, .text = asgn.target } })) return true;
                for (asgn.fields) |*f| {
                    if (visit(context, .{ .field = .{ .site = .assignment_field, .field = fieldRefs(f) } })) return true;
                }
            }
        },
        .label_apply, .terminal, .metatype_binding => {},
    }
    return false;
}

fn walkConts(
    conts: []const ast.Continuation,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    for (conts) |*cont| {
        if (walkCont(cont, view, context, visit)) return true;
    }
    return false;
}

/// Walk one continuation: its own when/produce slots, its node's slots, then
/// its child continuations — pre-order. Returns true when `visit` asked the
/// walk to stop early (probe hit).
pub fn walkCont(
    cont: *const ast.Continuation,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    if (view.skip_transformed and cont.is_transformed_subtree) return false;
    if (view.when_clauses) {
        if (cont.condition) |c| {
            if (visit(context, .{ .text = .{ .site = .cont_when, .text = c } })) return true;
        }
        if (cont.condition_expr) |e| {
            if (visit(context, .{ .expr = .{ .site = .cont_when, .expr = e } })) return true;
        }
        if (cont.post_condition) |pc| {
            if (visit(context, .{ .text = .{ .site = .cont_post_when, .text = pc } })) return true;
        }
    }
    if (view.produce_exprs) {
        for (cont.produce) |pf| {
            if (pf.type_text) |t| {
                if (visit(context, .{ .text = .{ .site = .produce_expr, .text = t } })) return true;
            }
        }
    }
    if (cont.node) |*node| {
        if (walkNode(node, view, context, visit)) return true;
    }
    return walkConts(cont.continuations, view, context, visit);
}

/// Walk a continuation slice — the shape every mention/use probe takes.
/// `visit` returning true stops the walk; the return value reports whether
/// it stopped (i.e. "the probe matched").
pub fn walkContRefs(
    conts: []const ast.Continuation,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    return walkConts(conts, view, context, visit);
}

/// Node-level entry for probes that own the `ast.Node` themselves (the
/// step-scanners at `needs_binding` sites): the same slot walk `walkCont`
/// applies to `cont.node`. Descent into named-branch bodies and
/// `conditional_block.nodes` still follows the view — a node-only probe
/// leaves every descent bit off.
pub fn walkNodeRefs(
    node: *const ast.Node,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    return walkNode(node, view, context, visit);
}

/// Branch-constructor-level entry for probes that own the
/// `ast.BranchConstructor` itself — the immediate-impl inlining scan reads
/// `immediate_impl.value` directly and never wraps it in a `Node`. Same
/// slot walk `walkNode` applies to `.branch_constructor`; the view's
/// `branch_ctors` bit gates it exactly as in `walkNodeRefs`.
pub fn walkBranchCtorRefs(
    bc: *const ast.BranchConstructor,
    view: View,
    context: anytype,
    comptime visit: fn (@TypeOf(context), Ref) bool,
) bool {
    if (!view.branch_ctors) return false;
    return walkBranchCtor(bc, context, visit);
}

const CollectContext = struct {
    refs: *std.ArrayList(Ref),
    allocator: std.mem.Allocator,
    oom: bool = false,
};

fn collectVisit(ctx: *CollectContext, ref: Ref) bool {
    if (ctx.oom) return true;
    ctx.refs.append(ctx.allocator, ref) catch {
        ctx.oom = true;
        return true;
    };
    return false;
}

/// The set-producing form: every ref the `view` yields, in walk order.
/// For probe consumers prefer `walkContRefs` — it early-outs and allocates
/// nothing.
pub fn collectContRefs(
    allocator: std.mem.Allocator,
    conts: []const ast.Continuation,
    view: View,
) error{OutOfMemory}![]Ref {
    var refs: std.ArrayList(Ref) = .empty;
    errdefer refs.deinit(allocator);
    var ctx = CollectContext{ .refs = &refs, .allocator = allocator };
    _ = walkContRefs(conts, view, &ctx, collectVisit);
    if (ctx.oom) return error.OutOfMemory;
    return refs.toOwnedSlice(allocator);
}

/// Walk a parsed expression leaf, invoking `visit` for each identifier it
/// references — the structured counterpart of the raw-text scans, mirroring
/// `collectExprRefs` semantics exactly: field-access objects count but the
/// member name does not, function-call args count but the callee does not,
/// literals count nothing.
pub fn walkExprRefs(
    expr: *const ast.Expression,
    context: anytype,
    comptime visit: fn (@TypeOf(context), []const u8) bool,
) bool {
    switch (expr.node) {
        .identifier => |id| return visit(context, id),
        .binary => |*b| {
            if (walkExprRefs(b.left, context, visit)) return true;
            return walkExprRefs(b.right, context, visit);
        },
        .unary => |*u| return walkExprRefs(u.operand, context, visit),
        .field_access => |*fa| return walkExprRefs(fa.object, context, visit),
        .grouped => |g| return walkExprRefs(g, context, visit),
        .builtin_call => |*bc| {
            for (bc.args) |a| {
                if (walkExprRefs(a, context, visit)) return true;
            }
            return false;
        },
        .array_index => |*ai| {
            if (walkExprRefs(ai.object, context, visit)) return true;
            return walkExprRefs(ai.index, context, visit);
        },
        .conditional => |*c| {
            if (walkExprRefs(c.condition, context, visit)) return true;
            if (walkExprRefs(c.then_expr, context, visit)) return true;
            return walkExprRefs(c.else_expr, context, visit);
        },
        .function_call => |*fc| {
            for (fc.args) |a| {
                if (walkExprRefs(a, context, visit)) return true;
            }
            return false;
        },
        .literal => return false,
    }
}
