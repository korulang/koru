const std = @import("std");
const ast = @import("ast");
const errors_mod = @import("errors");
const type_identity = @import("type_identity");

/// AST Transformation Infrastructure
/// Provides mutation primitives and context for safely transforming AST nodes
/// Core transformation context for tracking state during AST mutations
pub const TransformContext = struct {
    allocator: std.mem.Allocator,
    original_ast: *const ast.Program,
    current_ast: *ast.Program,
    parent_stack: std.ArrayList(*ast.Item),
    transforms_applied: std.StringHashMap(void),
    symbol_table: SymbolTable,

    pub fn init(allocator: std.mem.Allocator, source_file: *ast.Program) !TransformContext {
        var ctx = TransformContext{
            .allocator = allocator,
            .original_ast = source_file,
            .current_ast = source_file,
            .parent_stack = try std.ArrayList(*ast.Item).initCapacity(allocator, 0),
            .transforms_applied = std.StringHashMap(void).init(allocator),
            .symbol_table = try SymbolTable.init(allocator),
        };

        // Build symbol table from AST
        try ctx.symbol_table.buildFrom(source_file);

        return ctx;
    }

    pub fn deinit(self: *TransformContext) void {
        self.parent_stack.deinit(self.allocator);
        self.transforms_applied.deinit();
        self.symbol_table.deinit();
    }

    /// Track that we're entering a node during traversal
    pub fn pushParent(self: *TransformContext, item: *ast.Item) !void {
        try self.parent_stack.append(self.allocator, item);
    }

    /// Track that we're leaving a node during traversal
    pub fn popParent(self: *TransformContext) void {
        _ = self.parent_stack.pop();
    }

    /// Get the current parent node
    pub fn currentParent(self: *TransformContext) ?*ast.Item {
        if (self.parent_stack.items.len == 0) return null;
        return self.parent_stack.items[self.parent_stack.items.len - 1];
    }

    /// Check if a transformation has already been applied
    pub fn hasTransformed(self: *TransformContext, key: []const u8) bool {
        return self.transforms_applied.contains(key);
    }

    /// Mark a transformation as applied
    pub fn markTransformed(self: *TransformContext, key: []const u8) !void {
        try self.transforms_applied.put(key, {});
    }

    /// Check if an event can be safely inlined
    pub fn canInline(self: *TransformContext, event_path: ast.DottedPath) bool {
        const info = self.symbol_table.getEventInfo(event_path) orelse return false;

        // Can inline if:
        // - Has a proc implementation (not subflow)
        // - Is not recursive
        // - Is small (heuristic: less than 10 lines)
        return info.has_proc and
            !info.is_recursive and
            info.size_estimate < 10;
    }
};

/// Symbol table for tracking relationships between events, procs, and flows
pub const SymbolTable = struct {
    allocator: std.mem.Allocator,
    events: std.StringHashMap(EventInfo),
    procs: std.StringHashMap(ProcInfo),

    pub fn init(allocator: std.mem.Allocator) !SymbolTable {
        return .{
            .allocator = allocator,
            .events = std.StringHashMap(EventInfo).init(allocator),
            .procs = std.StringHashMap(ProcInfo).init(allocator),
        };
    }

    pub fn deinit(self: *SymbolTable) void {
        var event_iter = self.events.iterator();
        while (event_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
        }
        var proc_iter = self.procs.iterator();
        while (proc_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
        }
        self.events.deinit();
        self.procs.deinit();
    }

    pub fn buildFrom(self: *SymbolTable, source_file: *const ast.Program) !void {
        try self.buildFromItems(source_file.items, null);
    }

    fn buildFromItems(self: *SymbolTable, items: []const ast.Item, module_name: ?[]const u8) !void {
        for (items) |item| {
            switch (item) {
                .event_decl => |event| {
                    const path_str = try eventKey(self.allocator, event.path);
                    try self.events.put(path_str, EventInfo{
                        .module_name = module_name,
                        .path = event.path,
                        .input = event.input,
                        .branches = event.branches,
                        .return_type = event.return_type,
                        .return_phantom = event.return_phantom,
                        .input_is_compiler_supplied = event.isComptimeOnly() or event.hasAnnotation("transform"),
                        .input_is_transform = event.hasAnnotation("transform"),
                        .has_proc = false,
                        .has_subflow = false,
                        .is_recursive = false,
                        .size_estimate = 0,
                    });
                },
                .proc_decl => |proc| {
                    const path_str = try eventKey(self.allocator, proc.path);

                    // Mark that this event has a proc
                    if (self.events.getPtr(path_str)) |info| {
                        info.has_proc = true;
                        info.size_estimate = estimateProcSize(proc.body.text);
                    }

                    try self.procs.put(path_str, ProcInfo{
                        .path = proc.path,
                        .body = proc.body.text,
                    });
                },
                .flow => |flow| {
                    if (flow.impl_of) |impl_path| {
                        const path_str = try eventKey(self.allocator, impl_path);
                        defer self.allocator.free(path_str);
                        if (self.events.getPtr(path_str)) |info| {
                            info.has_subflow = true;
                        }
                    }
                },
                .immediate_impl => |ii| {
                    const path_str = try eventKey(self.allocator, ii.event_path);
                    defer self.allocator.free(path_str);
                    if (self.events.getPtr(path_str)) |info| {
                        info.has_subflow = true;
                    }
                },
                .module_decl => |module| {
                    // Declarations live inside modules too (the metacircular
                    // pipeline itself is a module) — recurse so lookups are
                    // whole-program.
                    try self.buildFromItems(module.items, module.logical_name);
                },
                else => {},
            }
        }
    }

    pub fn getEventInfo(self: *SymbolTable, path: ast.DottedPath) ?EventInfo {
        const path_str = eventKey(self.allocator, path) catch return null;
        defer self.allocator.free(path_str);
        return self.events.get(path_str);
    }

    fn estimateProcSize(body: []const u8) usize {
        // Simple heuristic: count lines
        var lines: usize = 0;
        for (body) |c| {
            if (c == '\n') lines += 1;
        }
        return lines;
    }
};

pub const EventInfo = struct {
    /// The declaring module's logical name (null = the entry module) — every
    /// param/return field of this event resolves in THIS module, never the
    /// caller's.
    module_name: ?[]const u8 = null,
    path: ast.DottedPath,
    /// Declared input shape (references the AST; valid while the AST lives).
    input: ast.Shape = .{ .fields = &.{} },
    /// Declared branches (references the AST; valid while the AST lives).
    branches: []const ast.Branch = &.{},
    /// Declared `-> T` single return type name (null if the event returns via
    /// named branches). A `[transform]` event lands as `-> SiteResult`; its
    /// RUNTIME value is a result struct the caller must field-access (e.g.
    /// std/fmt:ln's `{ text }`), never punned whole into a scalar param.
    return_type: ?[]const u8 = null,
    /// The `-> T<phantom>` obligation on the bare return, when declared. Read by
    /// the continuation desugar to tell an ISSUED output (`active!`) from an
    /// unowned one.
    return_phantom: ?[]const u8 = null,
    /// This event's INPUT is assembled by the compiler at the call site, not
    /// written by the author — a `[transform]` receives the site itself
    /// (`invocation` / `item` / `program` / `allocator`), and a Source or
    /// Expression parameter is comptime-only for the same reason. Its open
    /// parameters are therefore not slots: nothing there is a home for a
    /// runtime thread. `std/fmt:ln` and `std/io:print.ln` are the instances.
    /// `[comptime]` alone does NOT qualify — `frontend { ctx: CompilerContext }`
    /// runs at comptime and its `ctx` is an ordinary author-written parameter.
    input_is_compiler_supplied: bool = false,
    /// `[transform]` tors receive the site itself — EVERY input field is
    /// compiler-assembled, so none is a thread slot. Kept separate from
    /// `input_is_compiler_supplied` (which also fires on any comptime field):
    /// a MIXED tor — comptime `name: Expression` beside runtime
    /// `reg: string<!allocated>` — still has runtime slots the thread elects.
    input_is_transform: bool = false,
    has_proc: bool,
    has_subflow: bool,
    is_recursive: bool,
    size_estimate: usize,
};

pub const ProcInfo = struct {
    path: ast.DottedPath,
    body: []const u8,
};

/// Convert DottedPath to string for use as hashmap key
fn pathToString(allocator: std.mem.Allocator, path: ast.DottedPath) ![]const u8 {
    return std.mem.join(allocator, ".", path.segments);
}

/// Qualifier-aware hashmap key for event/proc lookup: `<qualifier>|<segments>`.
/// Same-named events in different modules must not collide once module items
/// are indexed, and post-canonicalization both decls and invocations carry the
/// module qualifier, so keying on it is symmetric.
fn eventKey(allocator: std.mem.Allocator, path: ast.DottedPath) ![]const u8 {
    var buf = try std.ArrayList(u8).initCapacity(allocator, 64);
    if (path.module_qualifier) |mq| {
        try buf.appendSlice(allocator, mq);
    }
    try buf.append(allocator, '|');
    for (path.segments, 0..) |segment, i| {
        if (i > 0) try buf.append(allocator, '.');
        try buf.appendSlice(allocator, segment);
    }
    return try buf.toOwnedSlice(allocator);
}

// ============================================================================
// AST Mutation Primitives
// ============================================================================

/// Clone an AST node (deep copy)
pub fn cloneNode(allocator: std.mem.Allocator, node: ast.Item) !ast.Item {
    switch (node) {
        .event_decl => |event| {
            return .{ .event_decl = try cloneEvent(allocator, event) };
        },
        .proc_decl => |proc| {
            return .{ .proc_decl = try cloneProc(allocator, proc) };
        },
        .flow => |flow| {
            return .{ .flow = try cloneFlow(allocator, flow) };
        },
        .host_line => |line| {
            return .{ .host_line = .{
                .content = try allocator.dupe(u8, line.content),
                .location = line.location,
                .module = if (line.module.len > 0) try allocator.dupe(u8, line.module) else "",
            } };
        },
        .comment => |c| {
            return .{ .comment = .{
                .content = try allocator.dupe(u8, c.content),
                .location = c.location,
                .module = if (c.module.len > 0) try allocator.dupe(u8, c.module) else "",
            } };
        },
        else => return node, // TODO: Implement other node types
    }
}

fn cloneEvent(allocator: std.mem.Allocator, event: ast.EventDecl) !ast.EventDecl {
    var branches = try allocator.alloc(ast.Branch, event.branches.len);
    for (event.branches, 0..) |branch, i| {
        branches[i] = try cloneBranch(allocator, branch);
    }

    return .{
        .path = try clonePath(allocator, event.path),
        .input = try cloneShape(allocator, event.input),
        .branches = branches,
        .is_public = event.is_public,
    };
}

fn cloneProc(allocator: std.mem.Allocator, proc: ast.ProcDecl) !ast.ProcDecl {
    // Clone annotations
    var annotations = try allocator.alloc([]const u8, proc.annotations.len);
    for (proc.annotations, 0..) |ann, i| {
        annotations[i] = try allocator.dupe(u8, ann);
    }

    const body_bindings = try allocator.alloc(ast.ScopeBinding, proc.body.scope.bindings.len);
    for (proc.body.scope.bindings, 0..) |b, i| {
        body_bindings[i] = .{
            .name = try allocator.dupe(u8, b.name),
            .type = try allocator.dupe(u8, b.type),
            .value_ref = try allocator.dupe(u8, b.value_ref),
        };
    }
    return .{
        .path = try clonePath(allocator, proc.path),
        .body = ast.Source{
            .text = try allocator.dupe(u8, proc.body.text),
            .location = proc.body.location,
            .scope = .{ .bindings = body_bindings },
            .phantom_type = if (proc.body.phantom_type) |pt| try allocator.dupe(u8, pt) else null,
        },
        .inline_flows = try cloneFlows(allocator, proc.inline_flows),
        .annotations = annotations,
        .body_file = if (proc.body_file) |file| try allocator.dupe(u8, file) else null,
        .target = if (proc.target) |t| try allocator.dupe(u8, t) else null,
        .location = proc.location,
        .module = try allocator.dupe(u8, proc.module),
    };
}

fn cloneFlows(allocator: std.mem.Allocator, flows: []const ast.Flow) ![]const ast.Flow {
    var result = try allocator.alloc(ast.Flow, flows.len);
    for (flows, 0..) |flow, i| {
        result[i] = try cloneFlow(allocator, flow);
    }
    return result;
}

fn cloneFlow(allocator: std.mem.Allocator, flow: ast.Flow) !ast.Flow {
    return .{
        .body = ast.rootSite(try cloneInvocation(allocator, flow.inv().*), try cloneContinuations(allocator, flow.body.continuations), .{ .file = "generated", .line = 0, .column = 0 }),
        .pre_label = if (flow.pre_label) |l| try allocator.dupe(u8, l) else null,
    };
}

/// A path clone MUST carry `module_qualifier`. Dropping it silently relocates
/// the call to the CURRENT module: `std/io:print.ln` becomes a local
/// `print.ln`, which then misresolves against whatever is nearby and reports a
/// tor nobody wrote. Pinned by 210_199.
fn clonePath(allocator: std.mem.Allocator, path: ast.DottedPath) !ast.DottedPath {
    var segments = try allocator.alloc([]const u8, path.segments.len);
    for (path.segments, 0..) |segment, i| {
        segments[i] = try allocator.dupe(u8, segment);
    }
    return .{
        .module_qualifier = if (path.module_qualifier) |mq| try allocator.dupe(u8, mq) else null,
        .segments = segments,
    };
}

fn cloneShape(allocator: std.mem.Allocator, shape: ast.Shape) !ast.Shape {
    var fields = try allocator.alloc(ast.Field, shape.fields.len);
    for (shape.fields, 0..) |field, i| {
        fields[i] = .{
            .name = try allocator.dupe(u8, field.name),
            .type = try allocator.dupe(u8, field.type),
        };
    }
    // Preserve `is_wildcard` (bare `*` payload) across clones.
    return .{ .fields = fields, .is_wildcard = shape.is_wildcard };
}

fn cloneBranch(allocator: std.mem.Allocator, branch: ast.Branch) !ast.Branch {
    return .{
        .name = try allocator.dupe(u8, branch.name),
        .payload = try cloneShape(allocator, branch.payload),
        // Preserve resume type + its phantom/obligation across clones (lossy before).
        .resume_type = if (branch.resume_type) |rt| try allocator.dupe(u8, rt) else null,
        .resume_phantom = if (branch.resume_phantom) |rp| try allocator.dupe(u8, rp) else null,
    };
}

fn cloneInvocation(allocator: std.mem.Allocator, invocation: ast.Invocation) !ast.Invocation {
    var args = try allocator.alloc(ast.Arg, invocation.args.len);
    for (invocation.args, 0..) |arg, i| {
        args[i] = try cloneArg(allocator, arg);
    }

    var annotations = try allocator.alloc([]const u8, invocation.annotations.len);
    for (invocation.annotations, 0..) |ann, i| {
        annotations[i] = try allocator.dupe(u8, ann);
    }

    var marks = try allocator.alloc([]const u8, invocation.marks.len);
    for (invocation.marks, 0..) |mark, i| {
        marks[i] = try allocator.dupe(u8, mark);
    }

    var return_binding_annotations = try allocator.alloc([]const u8, invocation.return_binding_annotations.len);
    for (invocation.return_binding_annotations, 0..) |ann, i| {
        return_binding_annotations[i] = try allocator.dupe(u8, ann);
    }

    return .{
        .path = try clonePath(allocator, invocation.path),
        .args = args,
        .annotations = annotations,
        .marks = marks,
        .inserted_by_tap = invocation.inserted_by_tap,
        .from_opaque_tap = invocation.from_opaque_tap,
        .source_module = if (invocation.source_module.len > 0)
            try allocator.dupe(u8, invocation.source_module)
        else
            "",
        .variant = if (invocation.variant) |v|
            try allocator.dupe(u8, v)
        else
            null,
        .return_binding = if (invocation.return_binding) |rb|
            try allocator.dupe(u8, rb)
        else
            null,
        .return_binding_annotations = return_binding_annotations,
        .return_destructure = try ast.copyDestructure(allocator, invocation.return_destructure),
        .return_destructure_named = invocation.return_destructure_named,
        .inline_body = if (invocation.inline_body) |ib|
            try allocator.dupe(u8, ib)
        else
            null,
        .preamble_code = if (invocation.preamble_code) |pc|
            try allocator.dupe(u8, pc)
        else
            null,
    };
}

fn cloneArg(allocator: std.mem.Allocator, arg: ast.Arg) !ast.Arg {
    // Field set mirrors ast_functional.cloneArg: source_value /
    // expression_value / parsed_expression are SHALLOW pointer copies, safe
    // under the single-compile-arena invariant. Dropping them loses
    // interpolated-string args — a cloned choke body's
    // `std/io:print.ln("saw {{ f:s }}")` emitted `__kw("\n", .{})`
    // (210_199), its format carried only in parsed_expression.
    return .{
        .name = try allocator.dupe(u8, arg.name),
        .value = try allocator.dupe(u8, arg.value),
        .source_value = arg.source_value,
        .expression_value = arg.expression_value,
        .parsed_expression = arg.parsed_expression,
        .phantom_type = if (arg.phantom_type) |pt| try allocator.dupe(u8, pt) else null,
        .had_explicit_label = arg.had_explicit_label,
        .reference_id = arg.reference_id,
        .reference_name = arg.reference_name,
    };
}

fn cloneArgs(allocator: std.mem.Allocator, args: []const ast.Arg) ![]ast.Arg {
    var result = try allocator.alloc(ast.Arg, args.len);
    for (args, 0..) |arg, i| {
        result[i] = try cloneArg(allocator, arg);
    }
    return result;
}

fn cloneFields(allocator: std.mem.Allocator, fields: []const ast.Field) ![]ast.Field {
    var result = try allocator.alloc(ast.Field, fields.len);
    for (fields, 0..) |field, i| {
        result[i] = .{
            .name = try allocator.dupe(u8, field.name),
            .type = try allocator.dupe(u8, field.type),
            // Preserve the field's VALUE and flags, not just name+type. A clone
            // that keeps only name+type turns a record body `{ f.ctx, f.message }`
            // into an empty `{ }`, so the bound `f` goes unused (KORU100). This is
            // the record-construct sibling of the plain_value/kind clone fixes:
            // faithful choke replication over a `=> failed { ... }` body needs it.
            // `expression` is shared (not deep-cloned); the clone does not own it.
            .module_path = if (field.module_path) |mp| try allocator.dupe(u8, mp) else null,
            .phantom = if (field.phantom) |p| try allocator.dupe(u8, p) else null,
            .type_annotations = blk: {
                const anns = try allocator.alloc([]const u8, field.type_annotations.len);
                for (field.type_annotations, 0..) |a, j| anns[j] = try allocator.dupe(u8, a);
                break :blk anns;
            },
            .is_source = field.is_source,
            .is_file = field.is_file,
            .is_embed_file = field.is_embed_file,
            .is_expression = field.is_expression,
            .is_invocation_meta = field.is_invocation_meta,
            .expression = field.expression,
            .expression_str = if (field.expression_str) |e| try allocator.dupe(u8, e) else null,
            .owns_expression = false,
        };
    }
    return result;
}

fn cloneSteps(allocator: std.mem.Allocator, steps: []ast.Step) ![]ast.Step {
    var result = try allocator.alloc(ast.Step, steps.len);
    for (steps, 0..) |step, i| {
        result[i] = try cloneStep(allocator, step);
    }
    return result;
}

fn cloneStep(allocator: std.mem.Allocator, step: ast.Step) !ast.Step {
    switch (step) {
        .invocation => |inv| return .{ .invocation = try cloneInvocation(allocator, inv) },
        .label_apply => |label| return .{ .label_apply = try allocator.dupe(u8, label) },
        .label_with_invocation => |lwi| return .{ .label_with_invocation = .{
            .label = try allocator.dupe(u8, lwi.label),
            .invocation = try cloneInvocation(allocator, lwi.invocation),
            .is_declaration = lwi.is_declaration,
        } },
        .label_jump => |lj| return .{ .label_jump = .{
            .label = try allocator.dupe(u8, lj.label),
            .args = try cloneArgs(allocator, lj.args),
        } },
        .terminal => return .terminal,
        .branch_constructor => |bc| return .{
            .branch_constructor = .{
                .branch_name = try allocator.dupe(u8, bc.branch_name),
                .fields = try cloneFields(allocator, bc.fields),
                // Preserve the single-plain-value form and its flags — a clone that
                // drops `plain_value` turns `=> failed f` into an empty record.
                .plain_value = if (bc.plain_value) |pv| try allocator.dupe(u8, pv) else null,
                .has_expressions = bc.has_expressions,
                .is_bare_return = bc.is_bare_return,
            },
        },
        else => return step,
    }
}

fn cloneContinuations(allocator: std.mem.Allocator, continuations: []const ast.Continuation) ![]const ast.Continuation {
    var result = try allocator.alloc(ast.Continuation, continuations.len);
    for (continuations, 0..) |cont, i| {
        const anns = if (cont.binding_annotations.len > 0) blk: {
            var list = try allocator.alloc([]const u8, cont.binding_annotations.len);
            for (cont.binding_annotations, 0..) |ann, j| {
                list[j] = try allocator.dupe(u8, ann);
            }
            break :blk list;
        } else &[_][]const u8{};
        const marks = if (cont.binding_marks.len > 0) blk: {
            var list = try allocator.alloc([]const u8, cont.binding_marks.len);
            for (cont.binding_marks, 0..) |mark, j| {
                list[j] = try allocator.dupe(u8, mark);
            }
            break :blk list;
        } else &[_][]const u8{};
        result[i] = .{
            .branch = try allocator.dupe(u8, cont.branch),
            .binding = if (cont.binding) |b| try allocator.dupe(u8, b) else null,
            .binding_annotations = anns,
            .binding_marks = marks,
            .destructure = try ast.copyDestructure(allocator, cont.destructure),
            .produce = try ast.copyDestructure(allocator, cont.produce),
            .destructure_named = cont.destructure_named,
            .binding_type = cont.binding_type,
            // Preserve the branch axis (`|` vs `!`) and catch-all markers — a
            // clone that resets `kind` would turn an effect arm into a terminal.
            .kind = cont.kind,
            .is_catchall = cont.is_catchall,
            .catchall_metatype = if (cont.catchall_metatype) |m| try allocator.dupe(u8, m) else null,
            .condition = if (cont.condition) |c| try allocator.dupe(u8, c) else null,
            .post_condition = if (cont.post_condition) |c| try allocator.dupe(u8, c) else null,
            .condition_expr = null,
            .node = if (cont.node) |node| try cloneStep(allocator, node) else null,
            .indent = cont.indent,
            .continuations = try cloneContinuations(allocator, cont.continuations),
            .is_transformed_subtree = cont.is_transformed_subtree,
            .location = cont.location,
        };
    }
    return result;
}

// These types are no longer in the AST structure but kept for reference
// The actual Step union handles these cases directly

/// Replace a node in the AST
pub fn replaceNode(ctx: *TransformContext, index: usize, new_node: ast.Item) !void {
    if (index >= ctx.current_ast.items.len) return error.IndexOutOfBounds;

    // Free the old node
    @constCast(&ctx.current_ast.items[index]).deinit(ctx.allocator);

    // Replace with new node
    @constCast(ctx.current_ast.items)[index] = new_node;
}

/// Insert a node after the specified index
pub fn insertAfter(ctx: *TransformContext, index: usize, new_node: ast.Item) !void {
    if (index >= ctx.current_ast.items.len) return error.IndexOutOfBounds;

    // Allocate new array with space for one more item
    var new_items = try ctx.allocator.alloc(ast.Item, ctx.current_ast.items.len + 1);

    // Copy items before insertion point
    for (ctx.current_ast.items[0 .. index + 1], 0..) |item, i| {
        new_items[i] = item;
    }

    // Insert new node
    new_items[index + 1] = new_node;

    // Copy items after insertion point
    for (ctx.current_ast.items[index + 1 ..], 0..) |item, i| {
        new_items[index + 2 + i] = item;
    }

    // Free old array and update
    ctx.allocator.free(ctx.current_ast.items);
    ctx.current_ast.items = new_items;
}

/// Remove a node from the AST
pub fn removeNode(ctx: *TransformContext, index: usize) !void {
    if (index >= ctx.current_ast.items.len) return error.IndexOutOfBounds;

    // Free the node being removed
    ctx.current_ast.items[index].deinit(ctx.allocator);

    // Allocate new array with one less item
    var new_items = try ctx.allocator.alloc(ast.Item, ctx.current_ast.items.len - 1);

    // Copy items before removal point
    for (ctx.current_ast.items[0..index], 0..) |item, i| {
        new_items[i] = item;
    }

    // Copy items after removal point
    for (ctx.current_ast.items[index + 1 ..], 0..) |item, i| {
        new_items[index + i] = item;
    }

    // Free old array and update
    ctx.allocator.free(ctx.current_ast.items);
    ctx.current_ast.items = new_items;
}

/// Find the index of a specific item in the AST
pub fn findNodeIndex(ctx: *TransformContext, target: *ast.Item) ?usize {
    for (ctx.current_ast.items, 0..) |*item, i| {
        if (item == target) return i;
    }
    return null;
}

// ============================================================================
// Point-free pipeline + choke desugar
// ============================================================================
//
// `~run = stage-a |> stage-b | failed f => failed f` parses as a chain of
// UNNAMED continuations (branch == "") with the choke handler(s) attached at
// the innermost step. Downstream (shape/flow checkers, emitter) only knows the
// canonical explicit-continuation pyramid, so this pass rewrites the chain,
// declaration-aware:
//
//   1. Each unnamed step is renamed to the producing stage's SURVIVOR branch —
//      the one declared terminal branch LEFT after the choke handlers claim
//      theirs (the thread follows ARITY, not polarity) — bound to a fresh
//      temp, and the payload threads into the next stage's single open input
//      field.
//   2. The choke handlers replicate at EVERY stage of the chain (their reach
//      is the whole lexical block). `!` effect arms clone through unchanged.
//      Claim is NAME-first, then TYPE-aware: every stage that declares the
//      claimed branch must carry the SAME payload shape (and if the enclosing
//      event declares it too, that shape is the reference). Mismatch → KORU031
//      at the choke site; the chain is left untouched (never guess, never
//      hand the host a silent type lie — 220_025).
//   3. The terminus closes the last stage's survivor into a branch
//      constructor producing the flow's own output.
//   4. A bare HEAD stage takes the flow's whole input by pun (`stage-a` →
//      `stage-a(ctx: ctx)`).
//
// If at any stage zero or more than one branch is left unclaimed — or a
// declaration can't be resolved — the chain is left UNTOUCHED and the
// downstream coverage wall (KORU022 "branch must be handled") forces explicit
// handling; the pass never guesses.
//
// Void chains (`a() |> b()`) also parse as unnamed continuations; the
// declaration lookup is what separates them — a producer with no declared
// terminal branches has nothing to thread and is left alone.

/// Stage-A desugar driver: build the symbol table, then walk every item
/// with `walk` under a fresh threading counter.
fn runDesugar(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
    comptime walk: fn (
        std.mem.Allocator,
        *SymbolTable,
        []const ast.Item,
        *usize,
        *errors_mod.ErrorReporter,
    ) std.mem.Allocator.Error!void,
) !void {
    var table = try SymbolTable.init(allocator);
    defer table.deinit();
    try table.buildFrom(program);

    var counter: usize = 0;
    try walk(allocator, &table, program.items, &counter, reporter);
}

/// Entry point: desugar every point-free chain in the program, in place.
/// `reporter` receives KORU031 when a choke claims a branch whose payload
/// shape disagrees across stages (type-aware claim wall).
pub fn desugarPointfreeChains(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, desugarItemsPointfree);
}

fn desugarItemsPointfree(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| {
                const enclosing: ?EventInfo = if (flow.impl_of) |p| table.getEventInfo(p) else null;
                try desugarSitePointfree(allocator, table, &flow.body, enclosing, counter, reporter, false);
            },
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    const enclosing: ?EventInfo = if (flow.impl_of) |p| table.getEventInfo(p) else null;
                    try desugarSitePointfree(allocator, table, &flow.body, enclosing, counter, reporter, false);
                }
            },
            .module_decl => |*module| try desugarItemsPointfree(allocator, table, module.items, counter, reporter),
            else => {},
        }
    }
}

/// Desugar one invocation site (a flow body or any continuation) and recurse.
/// `enclosing` is the declared event this flow implements — only set at the
/// flow root, where it supplies the bare head's punned input.
///
/// `claims_owned` says an ANCESTOR attempt already took responsibility for this
/// choke set — it reached choke collection and judged the claims against the
/// whole chain. When a chain declines, the recursion below re-enters at its
/// inner steps, and a suffix sees the same chokes over fewer stages: claims
/// that land on a stage the suffix dropped look dead from there. Only the
/// attempt that owns the claims may judge them. An ancestor that bailed at the
/// branch-count gate (a bare-return head, `root(doc): r |> object.get(…)`)
/// never collected them, so ownership passes down to the first attempt that
/// does — the wall follows the chokes, not the nesting.
fn desugarSitePointfree(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    site: *ast.Continuation,
    enclosing: ?EventInfo,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
    claims_owned: bool,
) std.mem.Allocator.Error!void {
    var collected_here = false;
    const transformed = try tryDesugarChain(allocator, table, site, enclosing, counter, reporter, claims_owned, &collected_here);
    if (transformed) return;
    _ = try reattachArmsToLastStep(allocator, site);
    for (@constCast(site.continuations)) |*child| {
        const child_claims_owned = if (isUnnamedStep(child)) (claims_owned or collected_here) else false;
        try desugarSitePointfree(allocator, table, child, null, counter, reporter, child_claims_owned);
    }
}

/// A chain written across lines — `A` / `|> B` / `| arm` — parses FLAT: three
/// siblings of one site. Sibling unnamed steps are already sequential (the
/// emitter concatenates them, which is what 220_020 pins), so the steps need no
/// rebuilding. The ARMS do: written at the steps' own level they belong to the
/// last step there, not to the head.
///
/// The rule is 210_174's, stated from the other side: an arm attaches to the
/// LAST STEP AT ITS OWN INDENTATION LEVEL. So an arm with no step at its level
/// is left exactly where it is — that is 210_174's wall (arms reaching past an
/// indented step onto a head that declares no branches), and it must keep
/// firing. This function moves arms that HAVE a home; it never invents one.
///
/// Only reached when `tryDesugarChain` declined. A branch-threading chain
/// rebuilds its own pyramid and returns before this — that path gates on the
/// HEAD's branch count, so a chain headed by a bare-return producer
/// (`seed(): n |> pick(n)`) falls through to here, which is precisely the shape
/// 210_190 pins.
fn reattachArmsToLastStep(
    allocator: std.mem.Allocator,
    site: *ast.Continuation,
) std.mem.Allocator.Error!bool {
    const kids = site.continuations;
    if (kids.len < 2) return false;

    // The chain's level is its steps' indentation. Steps that disagree are not
    // one flat chain and this rule does not govern them.
    var level: ?usize = null;
    for (kids) |*k| {
        if (!isUnnamedStep(k)) continue;
        if (level) |l| {
            if (k.indent != l) return false;
        } else level = k.indent;
    }
    const lvl = level orelse return false;

    // An arm attaches to the last step BEFORE it at the chain's level — the
    // step it visibly follows. "Last step at its level" is read in source
    // order: an arm written before every step keeps its flat-parse home on
    // the head. Moving it forward would invert the layout — `| row b`
    // followed by a same-level `|>` landed the row arm UNDER the step, and
    // the step's tor took the blame (`has no branch 'row'`, 690_367).
    const targets = try allocator.alloc(?usize, kids.len);
    defer allocator.free(targets);
    var last_step: ?usize = null;
    var moving: usize = 0;
    for (kids, 0..) |*k, i| {
        targets[i] = null;
        if (isUnnamedStep(k)) {
            last_step = i;
            continue;
        }
        if (k.branch.len > 0 and k.indent == lvl and last_step != null) {
            targets[i] = last_step;
            moving += 1;
        }
    }
    if (moving == 0) return false;

    // Publish each step's resolved arms AFTER the children it already
    // carried, then republish the site without the moved arms. `kept` holds
    // values, so the arms must merge into each step's list while the kids
    // array is still the source of truth.
    var kept = try std.ArrayList(ast.Continuation).initCapacity(allocator, kids.len - moving);
    errdefer kept.deinit(allocator);
    for (kids, 0..) |*k, i| {
        if (targets[i] != null) continue;
        const dest = try kept.addOne(allocator);
        dest.* = k.*;
        var extra: usize = 0;
        for (targets) |t| {
            if (t == i) extra += 1;
        }
        if (extra == 0) continue;
        const merged = try allocator.alloc(ast.Continuation, dest.continuations.len + extra);
        @memcpy(merged[0..dest.continuations.len], dest.continuations);
        var at = dest.continuations.len;
        for (kids, 0..) |*a, j| {
            if (targets[j] == i) {
                merged[at] = a.*;
                at += 1;
            }
        }
        dest.continuations = merged;
    }
    site.continuations = try kept.toOwnedSlice(allocator);
    return true;
}

/// An unnamed chain step: the `|>` continuation the parser produces for a
/// point-free stage (and for void-chain steps — the declaration lookup in
/// `tryDesugarChain` separates the two).
fn isUnnamedStep(c: *const ast.Continuation) bool {
    if (c.branch.len != 0) return false;
    if (c.is_catchall) return false;
    if (c.condition != null) return false;
    if (c.binding != null) return false;
    const n = c.node orelse return false;
    return n == .invocation;
}

fn countTerminalBranches(info: EventInfo) usize {
    var count: usize = 0;
    for (info.branches) |b| {
        if (b.kind == .terminal) count += 1;
    }
    return count;
}

/// The one declared terminal branch left after `claimed` names are removed.
/// Zero or several left → null (the chain must then be handled explicitly).
fn soleSurvivor(info: EventInfo, claimed: []const []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (info.branches) |b| {
        if (b.kind != .terminal) continue;
        var is_claimed = false;
        for (claimed) |name| {
            if (std.mem.eql(u8, name, b.name)) {
                is_claimed = true;
                break;
            }
        }
        if (is_claimed) continue;
        if (found != null) return null;
        found = b.name;
    }
    return found;
}

fn argNamed(args: []const ast.Arg, name: []const u8) bool {
    for (args) |a| {
        if (std.mem.eql(u8, a.name, name)) return true;
    }
    return false;
}

fn shapeHasField(shape: ast.Shape, name: []const u8) bool {
    for (shape.fields) |f| {
        if (std.mem.eql(u8, f.name, name)) return true;
    }
    return false;
}

/// Branch payload shape equality for choke claims. Phantom states ignored
/// (same rule as ShapeChecker.shapesEqual) — this wall is about the host
/// type the binding carries, not obligation polarity.
fn payloadShapesEqual(a: ast.Shape, b: ast.Shape) bool {
    if (a.is_wildcard or b.is_wildcard) return a.is_wildcard and b.is_wildcard;
    if (a.fields.len != b.fields.len) return false;
    for (a.fields) |field_a| {
        var found = false;
        for (b.fields) |field_b| {
            if (std.mem.eql(u8, field_a.name, field_b.name)) {
                if (!std.mem.eql(u8, field_a.type, field_b.type)) return false;
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

/// Human-readable payload summary for diagnostics: identity `string`,
/// struct `{ a: i64, b: string }`, void `(none)`, wildcard `*`.
fn formatPayload(allocator: std.mem.Allocator, shape: ast.Shape) ![]const u8 {
    if (shape.is_wildcard) return try allocator.dupe(u8, "*");
    if (shape.fields.len == 0) return try allocator.dupe(u8, "(none)");
    if (shape.fields.len == 1 and std.mem.eql(u8, shape.fields[0].name, "__type_ref")) {
        return try allocator.dupe(u8, shape.fields[0].type);
    }
    var buf = try std.ArrayList(u8).initCapacity(allocator, 32);
    errdefer buf.deinit(allocator);
    try buf.appendSlice(allocator, "{ ");
    for (shape.fields, 0..) |f, i| {
        if (i > 0) try buf.appendSlice(allocator, ", ");
        try buf.appendSlice(allocator, f.name);
        try buf.appendSlice(allocator, ": ");
        try buf.appendSlice(allocator, f.type);
    }
    try buf.appendSlice(allocator, " }");
    return try buf.toOwnedSlice(allocator);
}

fn branchNamed(info: EventInfo, name: []const u8) ?ast.Branch {
    for (info.branches) |b| {
        if (std.mem.eql(u8, b.name, name)) return b;
    }
    return null;
}

/// Enumerate every stage's declared branches for the KORU021 hint — a dead
/// claim is either a typo or a wrong model of the wire, and the author can
/// only tell which if the refusal prints the alphabet it checked against:
/// `obj.get(|found |not-found), arr.get(|found |out-of-range)`.
fn formatDeclaredBranches(allocator: std.mem.Allocator, stage_infos: []const EventInfo) ![]const u8 {
    var buf = try std.ArrayList(u8).initCapacity(allocator, 32);
    errdefer buf.deinit(allocator);
    for (stage_infos, 0..) |info, i| {
        if (i > 0) try buf.appendSlice(allocator, ", ");
        try buf.appendSlice(allocator, try pathToString(allocator, info.path));
        if (info.branches.len == 0) {
            try buf.appendSlice(allocator, "(no branches)");
            continue;
        }
        try buf.append(allocator, '(');
        for (info.branches) |b| {
            try buf.append(allocator, '|');
            try buf.appendSlice(allocator, b.name);
            try buf.append(allocator, ' ');
        }
        _ = buf.pop();
        try buf.append(allocator, ')');
    }
    return try buf.toOwnedSlice(allocator);
}

fn eventLeafName(info: EventInfo) []const u8 {
    if (info.path.segments.len == 0) return "<event>";
    return info.path.segments[info.path.segments.len - 1];
}

/// The single input field of `info` not already supplied by `args` — the slot
/// the threaded payload puns into. Zero or several open slots → null (the
/// thread has no unambiguous home; the stage must keep explicit parens).
fn soleOpenInputField(info: EventInfo, args: []const ast.Arg) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (info.input.fields) |f| {
        if (argNamed(args, f.name)) continue;
        if (found != null) return null;
        found = f.name;
    }
    return found;
}

fn appendedArgs(
    allocator: std.mem.Allocator,
    args: []const ast.Arg,
    name: []const u8,
    value: []const u8,
    explicit_label: bool,
) ![]const ast.Arg {
    var new_args = try allocator.alloc(ast.Arg, args.len + 1);
    for (args, 0..) |a, i| new_args[i] = a;
    new_args[args.len] = .{
        .name = try allocator.dupe(u8, name),
        .value = try allocator.dupe(u8, value),
        .had_explicit_label = explicit_label,
    };
    return new_args;
}

/// Does this choke belong on a stage producing `info`?
///
/// A choke claims BY NAME, and a stage can only be handled for a branch it
/// actually declares — a heterogeneous ladder (`| not-found` on `object.get`,
/// `| out-of-range` on `array.get`) is the normal case, not the exception.
/// This is the same name-match `soleSurvivor` already applies when it works
/// out what threads; replication without it clones dead arms onto stages that
/// never declare them, and the coverage wall rightly refuses them (KORU021).
///
/// `!` effect arms and catch-alls carry no terminal-branch name to match, so
/// they clone through to every stage unchanged.
fn chokeBelongsOn(info: EventInfo, choke: ast.Continuation) bool {
    if (choke.kind != .terminal) return true;
    if (choke.is_catchall or choke.branch.len == 0) return true;
    return branchNamed(info, choke.branch) != null;
}

/// `[first] ++ clones-of-the-chokes-this-stage-declares`, every element
/// stamped with `indent`.
fn levelContinuations(
    allocator: std.mem.Allocator,
    first: ast.Continuation,
    chokes: []const ast.Continuation,
    stage: EventInfo,
    indent: usize,
) ![]ast.Continuation {
    var mine = try std.ArrayList(ast.Continuation).initCapacity(allocator, chokes.len);
    defer mine.deinit(allocator);
    for (chokes) |c| {
        if (chokeBelongsOn(stage, c)) try mine.append(allocator, c);
    }

    var list = try allocator.alloc(ast.Continuation, 1 + mine.items.len);
    list[0] = first;
    list[0].indent = indent;
    const cloned = try cloneContinuations(allocator, mine.items);
    for (cloned, 0..) |c, i| {
        list[1 + i] = c;
        list[1 + i].indent = indent;
    }
    return list;
}

/// Detect and rewrite a point-free chain rooted at `site`. Returns true if the
/// site was rewritten (its whole subtree is then canonical); false leaves the
/// site untouched for normal recursion. All validation happens BEFORE any
/// mutation — a chain that cannot be fully resolved is left exactly as parsed.
fn tryDesugarChain(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    site: *ast.Continuation,
    enclosing: ?EventInfo,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
    claims_owned: bool,
    collected_here: *bool,
) std.mem.Allocator.Error!bool {
    const site_node = if (site.node) |*n| n else return false;
    if (site_node.* != .invocation) return false;

    // Quick gate: no unnamed invocation continuation here → no chain.
    var has_unnamed = false;
    for (site.continuations) |*child| {
        if (isUnnamedStep(child)) has_unnamed = true;
    }
    if (!has_unnamed) return false;

    const head_info = table.getEventInfo(site_node.invocation.path) orelse return false;
    if (countTerminalBranches(head_info) == 0) return false; // void chain — not ours

    // Past the gate: this attempt collects the chokes, so it owns judging them.
    collected_here.* = true;

    // ---- Collect the chain: stages, steps, choke handlers ----
    var stage_infos = try std.ArrayList(EventInfo).initCapacity(allocator, 4);
    defer stage_infos.deinit(allocator);
    var steps = try std.ArrayList(*ast.Continuation).initCapacity(allocator, 4);
    defer steps.deinit(allocator);
    var choke_ptrs = try std.ArrayList(*ast.Continuation).initCapacity(allocator, 4);
    defer choke_ptrs.deinit(allocator);
    var stage_local = try std.ArrayList(bool).initCapacity(allocator, 4);
    defer stage_local.deinit(allocator);

    try stage_infos.append(allocator, head_info);

    var cur: *ast.Continuation = site;
    while (true) {
        var unnamed: ?*ast.Continuation = null;
        for (@constCast(cur.continuations)) |*child| {
            if (isUnnamedStep(child)) {
                if (unnamed != null) return false; // two steps at one level: not a linear chain
                unnamed = child;
            } else {
                // Record choke handlers without recursing yet: if a later
                // check declines this chain, the caller walks each direct
                // child once instead of re-entering nested arms at every
                // ancestor step. An arm under a branchless stage is owned by
                // that stage's lowering (e.g. insert's `| row`), not a chain
                // claim, so the dead-claim check skips it.
                try choke_ptrs.append(allocator, child);
                try stage_local.append(allocator, stage_infos.items[stage_infos.items.len - 1].branches.len == 0);
            }
        }
        const step = unnamed orelse break;
        const info = table.getEventInfo(step.node.?.invocation.path) orelse return false;
        try steps.append(allocator, step);
        try stage_infos.append(allocator, info);
        cur = step;
    }
    if (steps.items.len == 0) return false;
    const n = steps.items.len;

    // ---- Validate: survivor per stage, thread slot per step, head pun ----
    var claimed = try std.ArrayList([]const u8).initCapacity(allocator, 4);
    defer claimed.deinit(allocator);
    for (choke_ptrs.items) |cp| try claimed.append(allocator, cp.branch);

    // TYPE-AWARE CHOKE CLAIM (KORU031): every stage that declares a claimed
    // branch must agree on its payload shape. Reference = enclosing event's
    // same-named branch when present (the analysis shape), else the first
    // stage that carries it. Name-only replication was the silent Zig leak
    // 220_025 pins.
    var type_mismatch = false;
    for (choke_ptrs.items) |choke| {
        if (choke.branch.len == 0 or choke.is_catchall) continue;
        var ref_payload: ?ast.Shape = null;
        var ref_label: []const u8 = "choke";
        if (enclosing) |encl| {
            if (branchNamed(encl, choke.branch)) |b| {
                ref_payload = b.payload;
                ref_label = eventLeafName(encl);
            }
        }
        for (stage_infos.items) |info| {
            const b = branchNamed(info, choke.branch) orelse continue;
            if (b.payload.is_wildcard) continue;
            if (ref_payload == null) {
                ref_payload = b.payload;
                ref_label = eventLeafName(info);
                continue;
            }
            if (payloadShapesEqual(ref_payload.?, b.payload)) continue;
            const expected = try formatPayload(allocator, ref_payload.?);
            defer allocator.free(expected);
            const actual = try formatPayload(allocator, b.payload);
            defer allocator.free(actual);
            try reporter.addErrorAtLocationWithHint(
                .KORU031,
                choke.location,
                "`| {s}` handled here, but has wrong type: '{s}' carries {s}, choke expects {s} (from '{s}')",
                .{ choke.branch, eventLeafName(info), actual, expected, ref_label },
                "a point-free choke claims by name across every stage — payload shapes must agree (see `analysis` in compiler.kz)",
                .{},
            );
            type_mismatch = true;
        }
    }
    if (type_mismatch) return false;

    // DEAD CLAIM (KORU021): a choke replicates only onto the stages that
    // declare it, so a claim no stage declares would be filtered away
    // everywhere and vanish — a mistyped `| faild` silently dropped, with the
    // real `| failed` failing coverage somewhere else entirely. The exactness
    // check therefore lives at the CHAIN, which is the scope a choke claims
    // over: every claim must land on at least one stage.
    var dead_claim = false;
    var declared_alphabet: ?[]const u8 = null;
    for (choke_ptrs.items, 0..) |choke, i| {
        if (claims_owned) break; // an ancestor already judged this choke set
        if (choke.kind != .terminal or choke.is_catchall or choke.branch.len == 0) continue;
        // An arm under a branchless stage is that stage's own continuation —
        // the stage's transform lowering owns it (insert's `| row`), so a
        // name no chain stage declares is not a dead claim.
        if (stage_local.items[i]) continue;
        var lands = false;
        for (stage_infos.items) |info| {
            if (branchNamed(info, choke.branch) != null) {
                lands = true;
                break;
            }
        }
        if (lands) continue;
        if (declared_alphabet == null)
            declared_alphabet = try formatDeclaredBranches(allocator, stage_infos.items);
        try reporter.addErrorAtLocationWithHint(
            .KORU021,
            choke.location,
            "no stage in this chain declares branch '{s}'",
            .{choke.branch},
            "a point-free choke claims by name over the whole chain — the chain declares {s}. Check the spelling against those; a name that isn't listed isn't a typo, it's a different model of what this call can return",
            .{declared_alphabet.?},
        );
        dead_claim = true;
    }
    if (dead_claim) return false;

    var survivors = try std.ArrayList([]const u8).initCapacity(allocator, n + 1);
    defer survivors.deinit(allocator);
    for (stage_infos.items) |info| {
        const s = soleSurvivor(info, claimed.items) orelse return false;
        try survivors.append(allocator, s);
    }

    var slots = try std.ArrayList([]const u8).initCapacity(allocator, n);
    defer slots.deinit(allocator);
    for (steps.items, 0..) |step, i| {
        const slot = soleOpenInputField(stage_infos.items[i + 1], step.node.?.invocation.args) orelse return false;
        try slots.append(allocator, slot);
    }

    // A bare head stage takes the flow's whole input by pun; every open head
    // field must exist on the enclosing event's input.
    var head_fill = try std.ArrayList([]const u8).initCapacity(allocator, 2);
    defer head_fill.deinit(allocator);
    for (head_info.input.fields) |f| {
        if (argNamed(site_node.invocation.args, f.name)) continue;
        const encl = enclosing orelse return false;
        if (!shapeHasField(encl.input, f.name)) return false;
        try head_fill.append(allocator, f.name);
    }

    // All gates passed — commit to rewriting by desugaring each choke
    // handler's own subtree once before cloning it across pyramid levels.
    var chokes = try std.ArrayList(ast.Continuation).initCapacity(allocator, choke_ptrs.items.len);
    defer chokes.deinit(allocator);
    for (choke_ptrs.items) |cp| {
        try desugarSitePointfree(allocator, table, cp, null, counter, reporter, false);
        try chokes.append(allocator, cp.*);
    }

    // ---- Build the canonical pyramid bottom-up ----
    var temps = try std.ArrayList([]const u8).initCapacity(allocator, n + 1);
    defer temps.deinit(allocator);
    for (0..n + 1) |_| {
        const t = try std.fmt.allocPrint(allocator, "__pf_t{d}", .{counter.*});
        counter.* += 1;
        try temps.append(allocator, t);
    }

    // Terminus: the last stage's survivor becomes the flow's own output.
    const term_name = survivors.items[n];
    const terminus = ast.Continuation{
        .branch = try allocator.dupe(u8, term_name),
        .binding = try allocator.dupe(u8, temps.items[n]),
        .condition = null,
        .node = .{ .branch_constructor = .{
            .branch_name = try allocator.dupe(u8, term_name),
            .fields = &.{},
            .plain_value = try allocator.dupe(u8, temps.items[n]),
            .has_expressions = true,
        } },
        .indent = 0,
        .continuations = &.{},
    };

    var inner: []ast.Continuation = try levelContinuations(allocator, terminus, chokes.items, stage_infos.items[n], n * 4);

    var i: usize = n;
    while (i > 0) {
        i -= 1;
        const step = steps.items[i];
        // Move the step's invocation (keeps location/source_module intact) and
        // thread the survivor payload into its open input field.
        var inv = step.node.?.invocation;
        inv.args = try appendedArgs(allocator, inv.args, slots.items[i], temps.items[i], true);
        const chain_cont = ast.Continuation{
            .branch = try allocator.dupe(u8, survivors.items[i]),
            .binding = try allocator.dupe(u8, temps.items[i]),
            .condition = null,
            .node = .{ .invocation = inv },
            .indent = 0,
            .continuations = inner,
        };
        inner = try levelContinuations(allocator, chain_cont, chokes.items, stage_infos.items[i], i * 4);
    }

    // Fill the bare head's punned input args, then swap in the new subtree.
    for (head_fill.items) |fname| {
        site_node.invocation.args = try appendedArgs(allocator, site_node.invocation.args, fname, fname, false);
    }
    site.continuations = inner;
    return true;
}

// ============================================================================
// Dedented-claim (choke) desugar for explicit pyramids
// ============================================================================
//
// .kz point-free chains get their choke from `|>` steps plus dedented `=>`
// arms, rewritten by desugarPointfreeChains above. Explicit .k pyramids —
// `| exact r1 |>` arms that carry the next call — have no unnamed steps for
// that pass to grab, so a refusal arm had to be re-typed at every level even
// when every level declared the same branch (`dup` is `dup`). This pass gives
// the canonical pyramid the same choke: an arm written at a SHALLOWER indent
// than the chain-spine arms is a CLAIM — it is lifted out of its local set
// and cloned into every continuation set in the subtree whose producer
// declares that branch and does not already arm it. Name-first, then
// payload-shape (KORU031 on disagreement, KORU021 when no producer in the
// subtree declares the name — the same walls the point-free choke holds).
// Everything downstream still sees the canonical pyramid; this is surface,
// not semantics.
//
// Spine detection: the chain-spine arms are the ones whose own `node`
// resolves to a tor declaring terminal branches AND which carry nested
// continuations — the `| exact rN |>` rungs. Claim arms are terminal named
// arms indented strictly below the shallowest spine arm. A set with no spine
// arms (leaf handlers, flat arm lists at one indent) yields no claims and is
// left exactly as parsed — the pass never guesses.

/// Entry point: rewrite dedented claim arms in every chain in the program.
pub fn desugarDedentClaims(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, desugarItemsDedentClaims);
}

fn desugarItemsDedentClaims(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| try dedentSiteClaims(allocator, table, &flow.body, reporter),
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    try dedentSiteClaims(allocator, table, &flow.body, reporter);
                }
            },
            .module_decl => |*module| try desugarItemsDedentClaims(allocator, table, module.items, counter, reporter),
            else => {},
        }
    }
}

/// The resolved declaration info for the invocation inside `cont`'s body — the producer of
/// `cont.continuations`. Null when the body is not a resolvable invocation.
fn dedentProducerInfo(table: *SymbolTable, cont: *const ast.Continuation) ?EventInfo {
    const node = if (cont.node) |*n| n else return null;
    if (node.* != .invocation) return null;
    return table.getEventInfo(node.invocation.path);
}

/// Shallowest indent among this set's chain-spine arms — the rungs whose
/// bodies invoke a branch-declaring tor and carry nested continuations.
/// Arms without nested continuations are leaf handlers and never set the
/// level; a set with no spine arms has no dedent axis and no claims.
fn dedentBlockIndent(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *const ast.Continuation,
) std.mem.Allocator.Error!?usize {
    _ = allocator;
    var best: ?usize = null;
    for (cont.continuations) |*arm| {
        if (arm.continuations.len == 0) continue;
        const info = dedentProducerInfo(table, arm) orelse continue;
        if (countTerminalBranches(info) == 0) continue;
        if (best == null or arm.indent < best.?) best = arm.indent;
    }
    return best;
}

fn isDedentClaimArm(arm: *const ast.Continuation, block_indent: usize) bool {
    if (arm.branch.len == 0) return false;
    if (arm.kind != .terminal) return false;
    if (arm.is_catchall) return false;
    return arm.indent < block_indent;
}

const DedentSetOwner = struct {
    cont: *ast.Continuation,
    info: ?EventInfo,
};

/// Every continuation in `cont`'s subtree owns one continuation set — its
/// `continuations` field — whose producer is `cont.node`'s invocation. Claim
/// arms are removed before this runs, so handler bodies never become claim
/// targets: a claim's reach is the chain, not the arms it feeds.
fn collectDedentSetOwners(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *ast.Continuation,
    out: *std.ArrayList(DedentSetOwner),
) std.mem.Allocator.Error!void {
    try out.append(allocator, .{ .cont = cont, .info = dedentProducerInfo(table, cont) });
    for (@constCast(cont.continuations)) |*arm| {
        try collectDedentSetOwners(allocator, table, arm, out);
    }
}

fn dedentSetHasArm(cont: *const ast.Continuation, branch: []const u8) bool {
    for (cont.continuations) |*arm| {
        if (arm.kind == .terminal and !arm.is_catchall and std.mem.eql(u8, arm.branch, branch)) return true;
    }
    return false;
}

/// Process one continuation site bottom-up: inner sets resolve their own
/// claims first, then this set's dedented arms are lifted and cloned into
/// every descendant set whose producer declares them.
fn dedentSiteClaims(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    site: *ast.Continuation,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(site.continuations)) |*arm| {
        try dedentSiteClaims(allocator, table, arm, reporter);
    }

    const block_indent = (try dedentBlockIndent(allocator, table, site)) orelse return;

    var claims = try std.ArrayList(ast.Continuation).initCapacity(allocator, 4);
    defer claims.deinit(allocator);
    var kept = try std.ArrayList(ast.Continuation).initCapacity(allocator, site.continuations.len);
    defer kept.deinit(allocator);
    for (site.continuations) |arm| {
        if (isDedentClaimArm(&arm, block_indent)) {
            // One claim per branch name — a repeated dedented arm would
            // clone twice and trip the duplicate-handler wall downstream.
            var dup = false;
            for (claims.items) |c| {
                if (std.mem.eql(u8, c.branch, arm.branch)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) try claims.append(allocator, arm);
        } else {
            try kept.append(allocator, arm);
        }
    }
    if (claims.items.len == 0) return;

    // VALIDATE FIRST — the tree stays untouched until every claim is judged.
    // Owners are collected over the kept arms only: claim bodies are handler
    // scope, not chain stages, so their subtrees never declare a claim target.
    // (These are value copies for now; only their resolved EventInfo is read.)
    var owners = try std.ArrayList(DedentSetOwner).initCapacity(allocator, 8);
    defer owners.deinit(allocator);
    for (kept.items) |*arm| {
        try collectDedentSetOwners(allocator, table, arm, &owners);
    }
    // The claim site's own set is a target too — claims naming branches its
    // producer declares are re-cloned onto it below.
    try owners.append(allocator, .{ .cont = site, .info = dedentProducerInfo(table, site) });

    // TYPE-AWARE CLAIM (KORU031): every producer declaring a claimed branch
    // must agree on its payload shape — the same wall the point-free choke
    // holds, reference taken from the first declaring stage.
    var type_mismatch = false;
    for (claims.items) |*claim| {
        if (claim.branch.len == 0) continue;
        var ref_payload: ?ast.Shape = null;
        var ref_label: []const u8 = "claim";
        for (owners.items) |owner| {
            const info = owner.info orelse continue;
            const b = branchNamed(info, claim.branch) orelse continue;
            if (b.payload.is_wildcard) continue;
            if (ref_payload == null) {
                ref_payload = b.payload;
                ref_label = eventLeafName(info);
                continue;
            }
            if (payloadShapesEqual(ref_payload.?, b.payload)) continue;
            const expected = try formatPayload(allocator, ref_payload.?);
            defer allocator.free(expected);
            const actual = try formatPayload(allocator, b.payload);
            defer allocator.free(actual);
            try reporter.addErrorAtLocationWithHint(
                .KORU031,
                claim.location,
                "`| {s}` claimed here, but has wrong type: '{s}' carries {s}, claim expects {s} (from '{s}')",
                .{ claim.branch, eventLeafName(info), actual, expected, ref_label },
                "a dedented claim replicates by name across the chain — payload shapes must agree",
                .{},
            );
            type_mismatch = true;
        }
    }
    if (type_mismatch) return;

    // DEAD CLAIM (KORU021): a claim replicates only onto producers that
    // declare it, so a name no producer declares would vanish — check the
    // spelling against the alphabet the subtree actually offers.
    var dead_claim = false;
    var declared_alphabet: ?[]const u8 = null;
    for (claims.items) |*claim| {
        var lands = false;
        for (owners.items) |owner| {
            const info = owner.info orelse continue;
            if (branchNamed(info, claim.branch) != null) {
                lands = true;
                break;
            }
        }
        if (lands) continue;
        if (declared_alphabet == null) {
            var infos = try std.ArrayList(EventInfo).initCapacity(allocator, owners.items.len);
            defer infos.deinit(allocator);
            for (owners.items) |owner| {
                if (owner.info) |info| try infos.append(allocator, info);
            }
            declared_alphabet = try formatDeclaredBranches(allocator, infos.items);
        }
        try reporter.addErrorAtLocationWithHint(
            .KORU021,
            claim.location,
            "no producer in this chain declares branch '{s}'",
            .{claim.branch},
            "a dedented claim replicates by name over the whole chain — the chain declares {s}. Check the spelling against those",
            .{declared_alphabet.?},
        );
        dead_claim = true;
    }
    if (dead_claim) return;

    // Claims are clean: lift them out of the local set, then replicate
    // top-down. Recursion — not a pre-collected owner list — because each
    // merge copies a set's arm elements by value into a fresh slice: a
    // pointer gathered beforehand goes stale the moment its parent set is
    // rewritten, which is exactly the alternating-level miss this shape
    // produced. Merging a set and THEN descending keeps every pointer live.
    site.continuations = try kept.toOwnedSlice(allocator);
    try dedentReplicateInto(allocator, table, site, claims.items);
}

/// Clone `claims` into `cont`'s continuation set wherever `cont.node`'s
/// producer declares the branch and the set does not already arm it, then
/// recurse into the pre-existing arms only — replicated clones are handler
/// bodies now, not chain stages, so their subtrees are never claim targets.
fn dedentReplicateInto(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *ast.Continuation,
    claims: []const ast.Continuation,
) std.mem.Allocator.Error!void {
    const pre_existing = cont.continuations.len;
    if (dedentProducerInfo(table, cont)) |info| {
        var landing = try std.ArrayList(ast.Continuation).initCapacity(allocator, claims.len);
        defer landing.deinit(allocator);
        for (claims) |*claim| {
            if (!chokeBelongsOn(info, claim.*)) continue;
            if (dedentSetHasArm(cont, claim.branch)) continue;
            try landing.append(allocator, claim.*);
        }
        if (landing.items.len > 0) {
            const clones = try cloneContinuations(allocator, landing.items);
            const target_indent = if (cont.continuations.len > 0)
                cont.continuations[0].indent
            else
                claims[0].indent;
            const clones_mut = @constCast(clones);
            for (clones_mut) |*c| c.indent = target_indent;
            const merged = try allocator.alloc(ast.Continuation, cont.continuations.len + clones.len);
            @memcpy(merged[0..cont.continuations.len], cont.continuations);
            @memcpy(merged[cont.continuations.len..], clones);
            cont.continuations = merged;
        }
    }
    for (@constCast(cont.continuations[0..pre_existing])) |*arm| {
        try dedentReplicateInto(allocator, table, arm, claims);
    }
}

// ============================================================================
// Inline scalar-bind pun
// ============================================================================
//
// A `: bind` names a scalar-return (or branch-payload) value; that name becomes
// a real symbol legal through the whole subtree (Koru forbids shadowing, so the
// name is unique). When a later invocation in that subtree declares an input
// field of the SAME name that the call site left unfilled, the pun synthesizes
// the explicit arg `field: field` — as if the author had typed it.
//
// This runs as a Stage-A desugar (after the point-free rewrite, before every
// checker), so the synthesized arg is explicit-form-equivalent by the time the
// structure and phantom-semantic passes see it: type and obligation validation
// treat a punned arg identically to a hand-written one. No phantom logic lives
// here — the pun only inserts the reference; correctness is the checkers' job.
//
// Scope rule: branch names are NOT durable symbols (a stage may repeat `| ctx`),
// so they thread only one step in the point-free desugar; a `: bind` IS a
// durable symbol, so its pun reaches its full subtree. No shadowing means the
// in-scope match is always unique — never ambiguous.

/// Entry point: synthesize binding-name puns across the program, in place.
/// One live binding, as the fill sees it.
///   `type`         — the value's own base type, which is what SELECTS it now.
///                    null when unknown (a destructured field), and an unknown
///                    type is never a candidate rather than a wildcard.
///   `producer_ret` — the declared return of the event that produced it, kept
///                    only for the KORU038 SiteResult guard below.
const ScopeEntry = struct {
    name: []const u8,
    type: ?[]const u8,
    producer_ret: ?[]const u8,
    /// Module the type was written in — the producing event's declaring
    /// module for return/payload binds, the current module for locals.
    writing_mod: type_identity.ModuleId = type_identity.MAIN_MODULE_ID,
};

/// The phantom part of a type text, or null: the LAST `<...>` group.
/// `*Pending<!open>` → `!open`; `i64` → null. Phantom states do not nest.
/// The nearest live binding that can fill `want` — innermost first.
/// NEAREST, never nearest-LIVE: liveness is not this pass's business. The
/// reference desugars into the AST before any checker runs, so the obligation
/// checker sees ordinary code and owns the verdict (KORU030). Skipping a spent
/// binding to reach a live one further out would make the same source bind
/// different values as obligations move, which is invisible and unpredictable.
fn nearestOfTypeG(allocator: std.mem.Allocator, ctx: PunCtx, scope: []const ScopeEntry, f: ast.Field, f_type: []const u8, param_mod: type_identity.ModuleId) ?ScopeEntry {
    var i = scope.len;
    while (i > 0) {
        i -= 1;
        const t = scope[i].type orelse continue;
        if (typeCanFillG(allocator, ctx, t, scope[i].writing_mod, f, f_type, param_mod)) return scope[i];
    }
    return null;
}

/// A live binding by NAME. The selector no longer uses this — it exists so a
/// DIAGNOSTIC can still say "you named something that looks like this slot, and
/// here is why it does not fit". Name is evidence about intent, never about
/// binding.
fn scopeFindByName(scope: []const ScopeEntry, name: []const u8) ?ScopeEntry {
    var i = scope.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, scope[i].name, name)) return scope[i];
    }
    return null;
}

fn scopeHas(scope: []const ScopeEntry, name: []const u8) bool {
    for (scope) |e| {
        if (std.mem.eql(u8, e.name, name)) return true;
    }
    return false;
}

/// The canonical type-identity context the pun passes carry: one module
/// graph + declared-type scope for the whole program, plus the module the
/// walker is currently inside.
const PunCtx = struct {
    graph: ?*const type_identity.ModuleGraph = null,
    scope: ?*const type_identity.TypeScope = null,
    current_mod: type_identity.ModuleId = type_identity.MAIN_MODULE_ID,
};

/// An event's declaring module → its graph id (entry module for null names).
fn punModOf(ctx: PunCtx, info: EventInfo) type_identity.ModuleId {
    const g = ctx.graph orelse return type_identity.MAIN_MODULE_ID;
    return g.moduleIdForLogicalName(info.module_name orelse "") orelse
        type_identity.MAIN_MODULE_ID;
}

/// ModuleId-strict fill check: base identity plus `phantomMatchesParam` for
/// the state axis. No string fallback — a fill we cannot resolve by ModuleId
/// is a refusal, not a guess.
fn typeCanFillG(
    allocator: std.mem.Allocator,
    ctx: PunCtx,
    binding_type: []const u8,
    binding_mod: type_identity.ModuleId,
    f: ast.Field,
    f_type: []const u8,
    param_mod: type_identity.ModuleId,
) bool {
    _ = f_type; // the param's own spelling stays in `f`; resolution needs no pre-split base
    const g = ctx.graph orelse return false;
    const sc: ?*const type_identity.TypeScope = ctx.scope;
    const bt = type_identity.resolveType(allocator, binding_type, null, null, binding_mod, g, sc) catch
        return false;
    defer bt.deinit(allocator);
    const pt = type_identity.resolveType(allocator, f.type, f.module_path, f.phantom, param_mod, g, sc) catch
        return false;
    defer pt.deinit(allocator);
    if (!type_identity.baseEql(bt, pt)) return false;
    return type_identity.phantomMatchesParam(allocator, bt.qual, f.phantom, pt, param_mod, g) catch false;
}

pub fn desugarBindingPuns(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    var table = try SymbolTable.init(allocator);
    defer table.deinit();
    try table.buildFrom(program);
    var graph = type_identity.ModuleGraph.buildFromProgram(allocator, program) catch null;
    defer if (graph) |*g| g.deinit();
    var scope_types = if (graph) |*g| (type_identity.TypeScope.buildFromPrograms(allocator, program, null, g) catch null) else null;
    defer if (scope_types) |*st| st.deinit();
    const ctx = PunCtx{
        .graph = if (graph) |*g| g else null,
        .scope = if (scope_types) |*st| st else null,
    };
    var thread_counter: usize = 0;

    // scope is a STACK of live bindings, innermost last, so "the nearest match"
    // is a search from the end. It was a name->type map until the selector moved
    // from NAME to TYPE (2026-07-28): a map has no notion of nearest, and a
    // branch payload recorded no type at all because nothing needed one.
    var scope = try std.ArrayList(ScopeEntry).initCapacity(allocator, 8);
    defer scope.deinit(allocator);
    try punItemsBinding(allocator, &table, program.items, &scope, &thread_counter, ctx, reporter);
}

fn punItemsBinding(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    scope: *std.ArrayList(ScopeEntry),
    counter: *usize,
    ctx: PunCtx,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| try punContinuationBinding(allocator, table, items, &flow.body, scope, counter, null, null, null, ctx.current_mod, implMarkerHead(flow), ctx, reporter),
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    try punContinuationBinding(allocator, table, items, &flow.body, scope, counter, null, null, null, ctx.current_mod, implMarkerHead(flow), ctx, reporter);
                }
            },
            .module_decl => |*module| {
                var inner = ctx;
                if (ctx.graph) |g| {
                    inner.current_mod = g.moduleIdForLogicalName(module.logical_name) orelse ctx.current_mod;
                }
                try punItemsBinding(allocator, table, module.items, scope, counter, inner, reporter);
            },
            else => {},
        }
    }
}

// ----------------------------------------------------------------------------
// The point-free thread: a `-> T` stage's value, bound by TYPE
// ----------------------------------------------------------------------------
//
// A `-> T` stage in a `|>` chain hands its value to the next step. That value
// has no name to bind by — having no name is what `-> T` MEANS — so it binds
// by TYPE: it fills the one UNFILLED parameter whose type it matches. Written
// arguments (including the ones the bind-pun above already synthesized) narrow
// the field first; then the type decides. Exactly one candidate binds; several
// is KORU093 naming them; none, with the call still incomplete, is KORU092.
// Pin: 210_176. Belief: `frag-the-thread-binds-by-type`.
//
// BASE TYPE ONLY. Phantom state lives on `Field.phantom` and in the decl's
// `return_phantom`, never inside `Field.type` / `return_type` — so the string
// compare here IS the base-type compare, and no phantom logic lives in this
// desugar (the invariant stated at the head of this section holds). A
// `*Multi<empty!>` thread finds `m: *Multi<!empty|!open>`; the phantom-semantic
// checker then validates the state exactly as it does for a hand-written arg.
// Two parameters differing ONLY in phantom state stay ambiguous, which is
// correct — the thread has no basis to choose.
//
// An OPTIONAL parameter (`?T`) is never a candidate, because an optional is
// never *unfilled*: omitting it is already a complete call. Not an exception —
// it is what "unfilled" means.

/// Where a thread's value lives, so a name for it can be minted on demand.
/// A `-> T` stage holds its value in the producing invocation's return bind; a
/// branch or effect ARM holds its payload in the continuation's own binding.
/// Both are the same situation — a value that has arrived with no name — which
/// is the situation the thread exists to serve.
const ThreadHolder = union(enum) {
    ret: *ast.Invocation,
    payload: *ast.Continuation,
};

/// The value a stage hands to the next `|>` step: where it lives (so a holder
/// name can be minted on demand) and the base type it carries.
const Thread = struct {
    holder: ThreadHolder,
    /// Module the threaded type was declared in (the producing event's).
    writing_mod: type_identity.ModuleId = type_identity.MAIN_MODULE_ID,
    /// The single value the thread carries (`-> T` stage, identity payload).
    type: []const u8,
    /// A RECORD payload's fields, when the thread carries a record and its
    /// consumer takes one field (the store give-back, 690_094). Mutually
    /// exclusive with `type` in practice: a record has no single type to
    /// thread, so `type` is left empty when `fields` is set.
    fields: ?[]const PayloadField = null,
};

/// A named payload field: the give-back record's `label: *String<...>`, etc.
const PayloadField = struct {
    name: []const u8,
    type: []const u8,
    writing_mod: type_identity.ModuleId = type_identity.MAIN_MODULE_ID,
};

/// An optional input (`?T`) is never *unfilled* — omitting it is already a
/// complete call — so it is never a thread candidate.
fn isOptionalInput(f: ast.Field) bool {
    return f.type.len > 0 and f.type[0] == '?';
}

/// Compiler-supplied inputs (Source / Expression / File / InvocationMeta) are
/// never author-written, so they are never a home for the thread either.
fn isCompilerSuppliedInput(f: ast.Field) bool {
    return f.is_source or f.is_file or f.is_embed_file or
        f.is_expression or f.is_invocation_meta;
}

/// Still open to the thread: not written, not defaulted, not optional, not
/// compiler-supplied. A declared default already completes the call — the
/// same exemption callSiteMustSupply makes for KORU080.
fn isOpenThreadSlot(f: ast.Field, args: []const ast.Arg) bool {
    if (argNamed(args, f.name)) return false;
    if (f.default != null) return false;
    if (isOptionalInput(f)) return false;
    if (isCompilerSuppliedInput(f)) return false;
    return true;
}

/// The name that holds the thread's value. A stage the author already named
/// (`stage(): r`, `| ok o`) is its own holder; an unnamed one gets a
/// synthesized bind — minted only at the moment a consumer is found, so a
/// thread nobody takes never invents a dead local for KORU100 to trip over.
///
/// The payload arm mints into `cont.binding`, which is also what makes the
/// linearity wall ("branch has payload but no binding") a truthful backstop
/// rather than an obstacle: a payload the thread carried away HAS a binding by
/// the time the checker looks, and one nothing consumed still does not.
fn threadHolderName(
    allocator: std.mem.Allocator,
    holder: ThreadHolder,
    counter: *usize,
) ![]const u8 {
    switch (holder) {
        .ret => |inv| {
            if (inv.return_binding) |rb| return rb;
            const name = try std.fmt.allocPrint(allocator, "__thread{d}", .{counter.*});
            counter.* += 1;
            inv.return_binding = name;
            return name;
        },
        .payload => |cont| {
            if (cont.binding) |b| return b;
            const name = try std.fmt.allocPrint(allocator, "__payload{d}", .{counter.*});
            counter.* += 1;
            cont.binding = name;
            return name;
        },
    }
}

/// `'a' (i64), 'b' (string)` — the open slots, for the no-home diagnostic.
fn formatOpenSlots(
    allocator: std.mem.Allocator,
    names: []const []const u8,
    types: []const []const u8,
) ![]const u8 {
    var buf = try std.ArrayList(u8).initCapacity(allocator, 48);
    errdefer buf.deinit(allocator);
    for (names, 0..) |nm, i| {
        if (i > 0) try buf.appendSlice(allocator, ", ");
        try buf.append(allocator, '\'');
        try buf.appendSlice(allocator, nm);
        try buf.appendSlice(allocator, "' (");
        try buf.appendSlice(allocator, types[i]);
        try buf.append(allocator, ')');
    }
    return try buf.toOwnedSlice(allocator);
}

/// `'base', 'incoming'` — the tied candidates, for the cannot-elect diagnostic.
fn formatQuotedNames(allocator: std.mem.Allocator, names: []const []const u8) ![]const u8 {
    var buf = try std.ArrayList(u8).initCapacity(allocator, 32);
    errdefer buf.deinit(allocator);
    for (names, 0..) |nm, i| {
        if (i > 0) try buf.appendSlice(allocator, ", ");
        try buf.append(allocator, '\'');
        try buf.appendSlice(allocator, nm);
        try buf.append(allocator, '\'');
    }
    return try buf.toOwnedSlice(allocator);
}

/// Fill this step's one type-matched open slot with the thread — or say, in
/// koru, why the thread has no unambiguous home there.
fn bindThreadIntoStep(
    allocator: std.mem.Allocator,
    node: *ast.Node,
    info: EventInfo,
    thread: Thread,
    counter: *usize,
    location: errors_mod.SourceLocation,
    ctx: PunCtx,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    const param_mod = punModOf(ctx, info);
    // A comptime transform's input is assembled by the compiler at the call
    // site, not written by the author. Its open parameters are not slots.
    // Comptime FIELDS are filtered per-field below — a mixed tor's runtime
    // parameters remain electable (615_051: rel-seed's `reg:` takes the
    // thread while `name: Expression` stays author-written).
    if (info.input_is_transform) return;

    var open_names = try std.ArrayList([]const u8).initCapacity(allocator, 4);
    defer open_names.deinit(allocator);
    var open_types = try std.ArrayList([]const u8).initCapacity(allocator, 4);
    defer open_types.deinit(allocator);
    var matches = try std.ArrayList([]const u8).initCapacity(allocator, 2);
    defer matches.deinit(allocator);

    for (info.input.fields) |f| {
        if (f.is_source or f.is_expression or
            std.mem.eql(u8, f.type, "Program")) continue;
        if (!isOpenThreadSlot(f, node.invocation.args)) continue;
        // Field.type carries the phantom stripped — `<!open>` lives in
        // Field.phantom. Splice it back for the comparison, or a consume
        // param reads as unqualified and the strict rule refuses the thread.
        const f_type = if (f.phantom) |ph|
            try std.fmt.allocPrint(allocator, "{s}<{s}>", .{ f.type, ph })
        else
            f.type;
        try open_names.append(allocator, f.name);
        try open_types.append(allocator, f_type);
        // The thread lands by the phantom system's own compatibility rule
        // (typeCanFill), not exact-string: the drain's owned payload
        // (`*Pending<open!>`) fills a consume parameter (`*Pending<!open>`)
        // because they are the same state, carry vs consume (690_107/109).
        if (typeCanFillG(allocator, ctx, thread.type, thread.writing_mod, f, f_type, param_mod)) try matches.append(allocator, f.name);
    }

    // A RECORD payload (the store give-back, 690_094): match each open slot
    // against the record's fields by the same rule, filling the slot with the
    // field path off the minted record binding.
    if (thread.fields) |flds| {
        for (info.input.fields) |f| {
            if (f.is_source or f.is_expression or
                std.mem.eql(u8, f.type, "Program")) continue;
            if (!isOpenThreadSlot(f, node.invocation.args)) continue;
            const f_type = if (f.phantom) |ph|
                try std.fmt.allocPrint(allocator, "{s}<{s}>", .{ f.type, ph })
            else
                f.type;
            for (flds) |fld| {
                if (!typeCanFillG(allocator, ctx, fld.type, fld.writing_mod, f, f_type, param_mod)) continue;
                const holder = try threadHolderName(allocator, thread.holder, counter);
                const path = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ holder, fld.name });
                node.invocation.args = try appendedArgs(allocator, node.invocation.args, f.name, path, true);
                break;
            }
        }
        return;
    }

    // Nothing is unfilled: the call the author wrote is already complete, so
    // the thread is not taken HERE. Whether the produce still lands — bound by
    // name, pun-advanced by the running-value pass — or dies unnamed is
    // decidable only after every thread pass has run: auditDeadThreads does
    // exactly that, and refuses the produce nobody can reach (210_322).
    if (open_names.items.len == 0) return;

    const step = eventLeafName(info);

    if (matches.items.len == 1) {
        const holder = try threadHolderName(allocator, thread.holder, counter);
        node.invocation.args = try appendedArgs(
            allocator,
            node.invocation.args,
            matches.items[0],
            holder,
            !std.mem.eql(u8, matches.items[0], holder),
        );
        return;
    }

    if (matches.items.len > 1) {
        const tied = try formatQuotedNames(allocator, matches.items);
        defer allocator.free(tied);
        try reporter.addErrorAtLocationWithHint(
            .KORU093,
            location,
            "'{s}' has {d} unfilled parameters accepting a {s}: {s} — the thread cannot elect between them",
            .{ step, matches.items.len, thread.type, tied },
            "write one of them at the call site; the thread fills whichever is left open (writing narrows, and what you write binds by name)",
            .{},
        );
        return;
    }

    if (open_names.items.len == 1) {
        try reporter.addErrorAtLocationWithHint(
            .KORU092,
            location,
            "nothing in '{s}' accepts a {s} — its parameter '{s}' is a {s}",
            .{ step, thread.type, open_names.items[0], open_types.items[0] },
            "a `|>` step takes the previous stage's `-> T` by TYPE into an unfilled parameter. Give '{s}' a {s} parameter, or write '{s}' explicitly and end the thread there.",
            .{ step, thread.type, open_names.items[0] },
        );
        return;
    }

    const listed = try formatOpenSlots(allocator, open_names.items, open_types.items);
    defer allocator.free(listed);
    try reporter.addErrorAtLocationWithHint(
        .KORU092,
        location,
        "nothing in '{s}' accepts a {s} — its unfilled parameters are {s}",
        .{ step, thread.type, listed },
        "a `|>` step takes the previous stage's `-> T` by TYPE into an unfilled parameter. Give '{s}' a {s} parameter, or write the remaining ones explicitly and end the thread there.",
        .{ step, thread.type },
    );
}

/// The thread `cont`'s own node hands downstream, if it produces one. Only a
/// declared `-> T` threads: a branch-carrying stage threads its PAYLOAD through
/// the point-free desugar above instead, and a `[transform]` result is a struct
/// the caller must field-access (`l.text`), never a value to pass whole.
fn threadProducedBy(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    node: *ast.Node,
    ctx: PunCtx,
) ?Thread {
    if (node.* != .invocation) return null;
    // A destructured return (`f(): { a, b }`) has no single name to hand on.
    if (node.invocation.return_destructure.len > 0) return null;
    const info = table.getEventInfo(node.invocation.path) orelse return null;
    if (info.input_is_compiler_supplied) return null;
    const rt = info.return_type orelse return null;
    if (isTransformResultReturn(rt)) return null;
    // return_type carries the base only — `-> *T<state!>`'s phantom lives in
    // return_phantom (ast.zig:469). Splice it back or the stage threads as bare
    // `*T`, and typeCanFill rightly refuses it into every qualified param
    // (`<!open>`, `<!empty|!open>`) — which is exactly the fill this thread
    // exists to make.
    const full: []const u8 = if (info.return_phantom) |rp|
        std.fmt.allocPrint(allocator, "{s}<{s}>", .{ rt, rp }) catch unreachable
    else
        rt;
    return .{ .holder = .{ .ret = &node.invocation }, .type = full, .writing_mod = punModOf(ctx, info) };
}

/// The type an ARM's payload threads as, or null if it does not thread.
///
/// A single-field payload (`| lo i64`, `! emit string`) is one value, so it is
/// exactly the thing a thread carries. Two shapes decline, and both decline for
/// the same reason — there is no single value to hand on:
///   - a WILDCARD payload (`| ok *`) has no declared shape to type;
///   - a MULTI-FIELD payload is a record, which the author reaches by
///     destructuring (`| ok { a, b }`), never by passing whole.
fn armPayloadType(allocator: std.mem.Allocator, info: EventInfo, branch_name: []const u8) ?[]const u8 {
    if (branch_name.len == 0) return null;
    for (info.branches) |br| {
        if (!std.mem.eql(u8, br.name, branch_name)) continue;
        if (br.payload.is_wildcard) return null;
        if (br.payload.fields.len != 1) return null;
        // Field.type carries the base stripped — the payload's `<state>` lives
        // in Field.phantom. Splice it back or `| ok *R<open!>` threads as `*R`
        // and cannot fill the consume param it was declared for.
        const f = br.payload.fields[0];
        return if (f.phantom) |ph|
            std.fmt.allocPrint(allocator, "{s}<{s}>", .{ f.type, ph }) catch unreachable
        else
            f.type;
    }
    return null;
}

/// `path` spells `std.store:<name>` — one segment under the std.store
/// qualifier.
fn isStdStoreCall(path: ast.DottedPath, name: []const u8) bool {
    const mq = path.module_qualifier orelse return false;
    return std.mem.eql(u8, mq, "std.store") and
        path.segments.len == 1 and
        std.mem.eql(u8, path.segments[0], name);
}

/// The payload type of a STORE-SYNTHESIZED arm (690_107/109): the drain
/// (`! discharge`) branch lives on the teardown event `create` synthesizes
/// AFTER the Stage-A fill runs, so the event table cannot type it. The seed
/// block on the `std/store:new(...)` invocation carries the column type —
/// resolve it the way the store does: a single owned column is
/// `*mod:Type<state!>`, normalized to `*Type<mod:state!>` (base without the
/// module qualifier, phantom with it), which is what the synthesized
/// teardown payload declares. Returns null for anything without a single
/// by-type candidate (a record payload — the give-back's multi-field shape).
fn storeSynthPayloadType(allocator: std.mem.Allocator, inv: *const ast.Invocation, branch: []const u8) ?[]const u8 {
    const is_new = isStdStoreCall(inv.path, "new");
    if (!is_new) return null;
    if (!std.mem.eql(u8, branch, "discharge")) return null;
    var seed: ?[]const u8 = null;
    for (inv.args) |a| {
        if (std.mem.eql(u8, a.name, "source")) seed = a.value;
    }
    const s = std.mem.trim(u8, seed orelse return null, " \t\n\r");
    if (s.len == 0 or s[0] != '*') return null;
    const lt = std.mem.lastIndexOfScalar(u8, s, '<') orelse return null;
    if (s[s.len - 1] != '>') return null;
    const type_part = s[1..lt];
    const phantom_part = s[lt + 1 .. s.len - 1];
    const tcolon = std.mem.lastIndexOfScalar(u8, type_part, ':') orelse return null;
    const type_name = type_part[tcolon + 1 ..];
    const module_slash = type_part[0..tcolon];
    var st = phantom_part;
    if (st.len > 0 and st[st.len - 1] == '!') st = st[0 .. st.len - 1];
    const state = if (std.mem.lastIndexOfScalar(u8, st, ':')) |pc| st[pc + 1 ..] else st;
    var mod_dot = std.ArrayList(u8).initCapacity(allocator, module_slash.len) catch return null;
    for (module_slash) |ch| {
        mod_dot.append(allocator, if (ch == '/') '.' else ch) catch return null;
    }
    return std.fmt.allocPrint(allocator, "*{s}<{s}:{s}!>", .{ type_name, mod_dot.items, state }) catch return null;
}

/// Normalize a seed column type for the give-back field list: an owned column
/// `*mod:Type<state!>` becomes `*Type<mod:state!>` (base without the module
/// qualifier, phantom with it — the store's own field_types normalization
/// plus the phantom), so its base can meet a consumer's `*Type` parameter.
/// Scalars pass through unchanged.
fn normalizeColumnType(allocator: std.mem.Allocator, ftype: []const u8) []const u8 {
    const t = std.mem.trim(u8, ftype, " \t\n\r");
    if (t.len == 0 or t[0] != '*') return allocator.dupe(u8, t) catch unreachable;
    const lt = std.mem.lastIndexOfScalar(u8, t, '<') orelse return allocator.dupe(u8, t) catch unreachable;
    if (t[t.len - 1] != '>') return allocator.dupe(u8, t) catch unreachable;
    const type_part = t[1..lt];
    const phantom_part = t[lt + 1 .. t.len - 1];
    const tcolon = std.mem.lastIndexOfScalar(u8, type_part, ':') orelse return allocator.dupe(u8, t) catch unreachable;
    const type_name = type_part[tcolon + 1 ..];
    const module_slash = type_part[0..tcolon];
    var st = phantom_part;
    if (st.len > 0 and st[st.len - 1] == '!') st = st[0 .. st.len - 1];
    const state = if (std.mem.lastIndexOfScalar(u8, st, ':')) |pc| st[pc + 1 ..] else st;
    var mod_dot = std.ArrayList(u8).initCapacity(allocator, module_slash.len) catch unreachable;
    for (module_slash) |ch| {
        mod_dot.append(allocator, if (ch == '/') '.' else ch) catch unreachable;
    }
    return std.fmt.allocPrint(allocator, "*{s}<{s}:{s}!>", .{ type_name, mod_dot.items, state }) catch unreachable;
}

/// The give-back `| full` payload's fields (690_094): the row record the
/// store reissues on a full insert — every user column, owned columns with
/// their `<state!>` phantom. Resolved from the store declaration's seed, like
/// the drain payload. Returns null for anything without named fields.
fn storeSynthPayloadFields(allocator: std.mem.Allocator, items: []const ast.Item, inv: *const ast.Invocation, branch: []const u8) ?[]const PayloadField {
    const is_insert = isStdStoreCall(inv.path, "insert");
    if (!is_insert) return null;
    if (!std.mem.eql(u8, branch, "full")) return null;
    var store_name: ?[]const u8 = null;
    for (inv.args) |a| {
        if (std.mem.eql(u8, a.name, "expr")) store_name = a.value;
    }
    const sname = store_name orelse return null;
    // Find the store's `new` declaration and read its seed.
    for (items) |pi| {
        if (pi != .flow) continue;
        const f = &pi.flow;
        if (f.body.node == null) continue;
        if (f.body.node.? != .invocation) continue;
        const ninv = &f.body.node.?.invocation;
        if (!isStdStoreCall(ninv.path, "new")) continue;
        var nm: ?[]const u8 = null;
        var seed: ?[]const u8 = null;
        for (ninv.args) |a| {
            if (std.mem.eql(u8, a.name, "expr")) nm = a.value;
            if (std.mem.eql(u8, a.name, "source")) seed = a.value;
        }
        if (nm == null or !std.mem.eql(u8, nm.?, sname)) continue;
        const sd = seed orelse return null;
        // Parse `name: type, name: type` — commas at top level (types carry
        // `<...>` but never a comma).
        var out = std.ArrayList(PayloadField).initCapacity(allocator, 4) catch return null;
        var depth: usize = 0;
        var start: usize = 0;
        var i: usize = 0;
        while (i <= sd.len) : (i += 1) {
            if (i < sd.len) {
                if (sd[i] == '<') depth += 1 else if (sd[i] == '>') depth -= 1;
            }
            if (i == sd.len or (depth == 0 and sd[i] == ',')) {
                const part = std.mem.trim(u8, sd[start..i], " \t\n\r");
                if (part.len > 0) {
                    if (std.mem.indexOfScalar(u8, part, ':')) |colon| {
                        const pname = std.mem.trim(u8, part[0..colon], " \t");
                        const ptype = normalizeColumnType(allocator, part[colon + 1 ..]);
                        out.append(allocator, .{ .name = allocator.dupe(u8, pname) catch unreachable, .type = ptype }) catch unreachable;
                    }
                }
                start = i + 1;
            }
        }
        if (out.items.len == 0) return null;
        return out.toOwnedSlice(allocator) catch null;
    }
    return null;
}

// ----------------------------------------------------------------------------
// The flow's return terminus: the last step's `-> T` IS the flow's `-> T`
// ----------------------------------------------------------------------------
//
// A flow declaring `-> T` is done when its chain has produced a `T`. Writing
// `last-step(): v -> v` names a value for one line in order to hand it straight
// back — it says nothing the two signatures do not already say — so the
// terminus is synthesized instead, matched by TYPE.
//
// This is the courtesy a BRANCH terminus already gets. `tryDesugarChain` above
// builds the branch terminus for a branch-carrying chain, which is why
// `~analysis` ends at its last stage with only a dedented `| failed` choke and
// no `| ctx c5 => ctx c5`. A bare return had no such path: the value simply
// went nowhere, and Zig said so ("function with non-void return type 'i64'
// implicitly returns") in a file the author never opened. Pin: 210_184.
//
// The rule reaches a LINEAR chain only — every level exactly one unnamed `|>`
// step and nothing else, down to a level with none. Any other shape (a branch
// arm, a choke, an effect arm, a fork) says where the flow's value comes from
// in a way this rule does not govern, and a single call with no `|>` at all is
// its own last step.

/// The last step of a flow body that is a linear point-free chain, or null if
/// the body is any other shape.
///
/// EFFECT arms are walked past. An `! arm` is a yield point hanging off a step;
/// it says nothing about where the flow's VALUE comes from, so a chain wearing
/// one is still a chain and its last step still produces the flow's output.
/// Everything else at a level DOES say where the value comes from — a terminal
/// `| branch` arm, a catch-all, or an already-written `-> v` terminus — and
/// this rule never overrides an answer the author gave.
fn linearChainLastStep(body: *ast.Continuation) ?*ast.Continuation {
    var cur: *ast.Continuation = body;
    while (true) {
        var step: ?*ast.Continuation = null;
        for (@constCast(cur.continuations)) |*child| {
            if (isUnnamedStep(child)) {
                if (step != null) return null; // two steps at one level: not linear
                step = child;
                continue;
            }
            if (child.kind == .effect and !child.is_catchall) continue;
            return null;
        }
        cur = step orelse return cur;
    }
}

/// The name holding the value the flow produces. A last step the author already
/// bound is its own holder; an unbound one gets a synthesized bind — precisely
/// the `: v` the author would otherwise have had to write.
fn returnHolderName(
    allocator: std.mem.Allocator,
    inv: *ast.Invocation,
    counter: *usize,
) ![]const u8 {
    if (inv.return_binding) |rb| return rb;
    const name = try std.fmt.allocPrint(allocator, "__ret{d}", .{counter.*});
    counter.* += 1;
    inv.return_binding = name;
    return name;
}

/// Entry point: give every `-> T` flow whose chain ends without one the
/// terminus its last step already earned.
pub fn desugarFlowReturnTerminus(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, terminusItems);
}

fn terminusItems(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| try addFlowReturnTerminus(allocator, table, flow, counter, reporter),
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    try addFlowReturnTerminus(allocator, table, flow, counter, reporter);
                }
            },
            .module_decl => |*module| try terminusItems(allocator, table, module.items, counter, reporter),
            else => {},
        }
    }
}

fn addFlowReturnTerminus(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    flow: *ast.Flow,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    // An inline body is emitted verbatim; there is no chain here to read.
    if (flow.inline_body != null) return;

    // A top-level statement implements nothing and produces nothing.
    const impl = flow.impl_of orelse return;
    const encl = table.getEventInfo(impl) orelse return;
    // A branch-returning flow gets its terminus from the point-free desugar.
    const want = encl.return_type orelse return;
    // A `[transform]`'s lowering constructs its own SiteResult.
    if (isTransformResultReturn(want)) return;

    const last = linearChainLastStep(&flow.body) orelse return;
    const node = if (last.node) |*n| n else return;
    if (node.* != .invocation) return;

    const step = table.getEventInfo(node.invocation.path) orelse return;

    // A step that IS a `[transform]` declares `-> SiteResult`, and a SiteResult
    // is a compile-time rewrite instruction, not the value the site leaves
    // behind at runtime. The invocation is replaced before emission, so the
    // chain's real terminus is whatever the replacement produces — and no
    // declaration anywhere states that. Reading `SiteResult` as the runtime type
    // refused `~orisha:handler = orisha:router(req)`, the documented shape of
    // every Orisha server, with a sentence about a type the program never has.
    //
    // The `want` side is already exempted for exactly this reason, four lines
    // up. This is the same fact on the other side of the comparison, and
    // EventInfo.return_type's own comment has said it all along.
    if (isTransformResultReturn(step.return_type)) return;

    // A step with declared TERMINAL branches produces no bare value, and the
    // branch-coverage wall already has the better sentence for that shape.
    // Effect branches do not count: an event has EITHER `-> T` OR terminal
    // branches, but a `-> T` event may still declare `!` arms, and it produces
    // its value all the same.
    if (countTerminalBranches(step) > 0) return;

    const flow_name = eventLeafName(encl);
    const leaf = eventLeafName(step);

    const got = step.return_type orelse {
        try reporter.addErrorAtLocationWithHint(
            .KORU094,
            last.location,
            "'{s}' declares `-> {s}`, but its chain ends at '{s}', which produces no value",
            .{ flow_name, want, leaf },
            "a chain satisfies its flow's `-> {s}` when its LAST step returns one. End on a step that produces a {s}, or drop the `-> {s}` from '{s}'.",
            .{ want, want, want, flow_name },
        );
        return;
    };

    if (!std.mem.eql(u8, got, want)) {
        try reporter.addErrorAtLocationWithHint(
            .KORU094,
            last.location,
            "'{s}' declares `-> {s}`, but its chain ends at '{s}', which produces a {s}",
            .{ flow_name, want, leaf, got },
            "the last step's return type IS the flow's return — nothing converts between them. End the chain on a step returning {s}.",
            .{want},
        );
        return;
    }

    // The types agree, so the value the last step produces IS the flow's
    // output. Synthesize exactly the `-> v` the author would have written.
    const holder = try returnHolderName(allocator, &node.invocation, counter);
    // APPEND, never replace: the last step may already carry effect arms, and
    // they are its handlers. The terminus goes first, matching the chain-then-
    // arms order `levelContinuations` builds for the branch pyramid.
    const existing = last.continuations;
    const conts = try allocator.alloc(ast.Continuation, existing.len + 1);
    conts[0] = .{
        .branch = try allocator.dupe(u8, ""),
        .binding = null,
        .condition = null,
        .node = .{ .branch_constructor = .{
            .branch_name = try allocator.dupe(u8, ""),
            .fields = &.{},
            .plain_value = try allocator.dupe(u8, holder),
            .has_expressions = true,
            .is_bare_return = true,
        } },
        .indent = last.indent,
        .continuations = &.{},
    };
    for (existing, 0..) |c, i| conts[1 + i] = c;
    last.continuations = conts;
}

/// A `[transform]` event's declared single-return type. Its RUNTIME value is a
/// result struct (not the type name itself) that the caller must field-access
/// (std/fmt:ln → `{ text }`), never pun whole into a scalar param.
fn isTransformResultReturn(return_type: ?[]const u8) bool {
    const rt = return_type orelse return false;
    return std.mem.eql(u8, rt, "SiteResult");
}

/// A string-typed parameter — the class RULING 3 governs. A whole result struct
/// punned into a string param is the leak; a struct-typed param could legitimately
/// receive a struct, so the KORU038 wall is scoped to string params only.
fn isStringParamType(type_str: []const u8) bool {
    return std.mem.eql(u8, type_str, "string") or
        std.mem.eql(u8, type_str, "[]const u8") or
        std.mem.eql(u8, type_str, "[]u8");
}

/// Fill this invocation's unfilled fields from in-scope bindings, then descend
/// with this continuation's own binding added to scope for its subtree.
/// True when `flow` is an impl body (`impl_of` set) whose head invocation
/// is the self-marker: args=[] and path segments equal the implemented
/// event's. Such heads are declaration entries, not call sites — arity
/// (KORU080) and thread-fill (KORU092) must both skip them
/// (toolchain-gaps 16).
fn implMarkerHead(flow: *const ast.Flow) bool {
    const impl_path = flow.impl_of orelse return false;
    const node = flow.body.node orelse return false;
    if (node != .invocation) return false;
    const inv = &node.invocation;
    if (inv.args.len != 0) return false;
    if (inv.path.segments.len != impl_path.segments.len) return false;
    for (inv.path.segments, impl_path.segments) |a, b| {
        if (!std.mem.eql(u8, a, b)) return false;
    }
    return true;
}

fn punContinuationBinding(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    cont: *ast.Continuation,
    scope: *std.ArrayList(ScopeEntry),
    counter: *usize,
    thread: ?Thread,
    payload_type: ?[]const u8,
    payload_fields: ?[]const PayloadField,
    payload_mod: type_identity.ModuleId,
    skip_head_thread_fill: bool,
    ctx: PunCtx,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    // The names this continuation introduces into scope are added in two phases
    // relative to the step-1 fill of cont.node, keyed by WHERE the value is
    // produced:
    //   PHASE A (before the fill) — a BRANCH PAYLOAD binding (`| emit text`,
    //     `| ok x`). The payload is produced UPSTREAM (the emitting event / a
    //     prior branch), so cont.node here is a CONSUMER that may legitimately
    //     pun the payload into its own unfilled args. Seeding it first is what
    //     lets `! emit text |> render-at(x:5)` fill `text` implicitly (210_157).
    //   PHASE B (after the fill) — a RETURN bind (`producer(): x`) or a
    //     destructured return. That value is produced BY cont.node itself, so it
    //     must NOT pun into the very invocation that produces it.
    // No shadowing means a name added here cannot already be live — but we guard
    // anyway and only remove names we actually added. A return bind carries its
    // producer's declared return type so a downstream pun can tell a transform
    // result struct (SiteResult) from a plain scalar.
    const scope_mark = scope.items.len;

    // Phase A: branch payload — in scope BEFORE this node's fill (upstream value).
    // Its TYPE is `payload_type`, which the parent resolved via armPayloadType;
    // recording it is what lets a payload bind be selected by type at all.
    // `_` is a discard, not a binding — left out so a typed payload sink never
    // pun-fills a param (`| ok _ |> use()` emitted `.n = _`).
    if (cont.binding) |b| {
        if (!std.mem.eql(u8, b, "_") and !scopeHas(scope.items, b)) {
            try scope.append(allocator, .{ .name = b, .type = payload_type, .producer_ret = null, .writing_mod = payload_mod });
        }
    }

    // 1. Fill unfilled input fields from bindings already in scope — including
    //    this continuation's own branch payload (phase A), but NOT its return
    //    bind (phase B, added after this), so a value never puns into the very
    //    invocation that produces it.
    // THIS ARM'S OWN PAYLOAD IS NEARER THAN ANY ENCLOSING BIND. An unbound arm
    // carries a value that arrived HERE; a bind in scope arrived further out.
    // The thread below (step 1b) places it, so the scope fill must not claim a
    // slot the payload is about to take — otherwise the fill wins purely because
    // it runs first, and nearest-first is decided by pass order rather than by
    // nearness. Same defect shape as 690_090, and it only became reachable when
    // the fill'''s selector widened from name to type.
    //
    // REACHES USER-DECLARED ARMS ONLY (210_191). This pass is a Stage-A desugar,
    // so a branch a LATER transform synthesizes — std/store'''s `| full`, `| item`
    // — does not exist yet and has no payload type to offer. Those arms must
    // name their payload and pass it explicitly.
    const own_payload_type: ?[]const u8 = blk: {
        if (thread != null) break :blk null;
        if (cont.binding != null or cont.destructure.len > 0) break :blk null;
        break :blk payload_type;
    };

    if (cont.node) |*node| {
        if (node.* == .invocation) {
            if (table.getEventInfo(node.invocation.path)) |info| {
                for (info.input.fields) |f| {
                    if (!isOpenThreadSlot(f, node.invocation.args)) continue;
                    if (own_payload_type) |opt| {
                        if (std.mem.eql(u8, opt, f.type)) continue; // step 1b takes it
                    }
                    // Field.type carries the phantom stripped — the slot's real
                    // requirement is `<!open>`/`<open!>`, spliced back here or
                    // the strict rule reads the param as unqualified.
                    const f_type = if (f.phantom) |ph|
                        try std.fmt.allocPrint(allocator, "{s}<{s}>", .{ f.type, ph })
                    else
                        f.type;
                    // A RECORD payload (the store give-back, 690_094) claims the
                    // slots its fields match — the record-thread in step 1b
                    // places them, and an ENCLOSING bind must not win a slot the
                    // nearer payload field is about to take (the same
                    // nearest-first rule own_payload_type rides).
                    if (payload_fields) |flds| {
                        var claimed = false;
                        for (flds) |fld| {
                            if (typeCanFillG(allocator, ctx, fld.type, fld.writing_mod, f, f_type, punModOf(ctx, info))) {
                                claimed = true;
                                break;
                            }
                        }
                        if (claimed) continue;
                    }

                    // A `|>` produce is the NEAREST binding of its type — the
                    // value that just arrived — so every open slot it can fill
                    // is reserved for the election in step 1b, the same way
                    // own_payload_type reserves the arm's payload above. Let
                    // the fill run first on these slots and the nearer value
                    // loses purely by pass order (same defect shape as
                    // 690_090): a stale bind takes the slot, the produce is
                    // computed and discarded, and KORU093's election dissolves
                    // into a silent fill whenever a compatible binding is in
                    // scope. The arm guard never reached this thread.
                    if (thread) |th| {
                        if (typeCanFillG(allocator, ctx, th.type, th.writing_mod, f, f_type, punModOf(ctx, info))) continue;
                    }

                    // TEACHING GUARD (KORU038), kept alive across the selector
                    // change. A `std/fmt:ln(...): text` bind is a RESULT STRUCT,
                    // so it can never type-match a `string` slot — the fill below
                    // simply declines and the call goes out incomplete, which
                    // reaches the author as a raw host error. The author's intent
                    // is legible from the NAME they chose, so say the useful
                    // thing instead: reach the field. Name is evidence about
                    // intent here, never about binding.
                    if (scopeFindByName(scope.items, f.name)) |named| {
                        if (isTransformResultReturn(named.producer_ret) and isStringParamType(f.type)) {
                            try reporter.addErrorAtLocationWithHint(
                                .KORU038,
                                cont.location,
                                "cannot fill '{s}' by punning binding '{s}' — '{s}' names a formatted-result struct, not a plain value",
                                .{ f.name, f.name, f.name },
                                "reach the field explicitly: write `{s}: {s}.{s}` (a std/fmt result carries its string in `.{s}`). A bare `{s}` puns the whole result struct into the parameter.",
                                .{ f.name, f.name, f.name, f.name, f.name },
                            );
                            continue;
                        }
                    }

                    if (nearestOfTypeG(allocator, ctx, scope.items, f, f_type, punModOf(ctx, info))) |picked| {
                        _ = picked.producer_ret;
                        // RULING 3: the in-scope binding `f.name` is a whole
                        // transform result struct (producer returns SiteResult).
                        // Punning it into this scalar/string param would emit
                        // invalid Zig (`.text = text` where `text` is a struct).
                        // Reject at the koru level with a source line that guides
                        // to the field access, instead of leaking the raw Zig
                        // type error. (Every passing fmt test field-accesses the
                        // result — `l.text` — never bare `l`.)
                        node.invocation.args = try appendedArgs(
                            allocator,
                            node.invocation.args,
                            f.name,
                            picked.name,
                            !std.mem.eql(u8, f.name, picked.name),
                        );
                    }
                }
            }
        }
    }

    // 1b. THE THREAD. The upstream `-> T` value lands in the one UNFILLED
    //    parameter whose type it matches. It runs AFTER the name fill above, so
    //    a name-punned arg counts as written and narrows the field exactly like
    //    a hand-written one — the bright line is written versus not written.
    //    An ARM's own payload IS the thread when the author wrote no binder for
    //    it (`| lo |> tally(tag: "abc")`, `! emit |> render-at(x: 5)`). The
    //    value arrives from upstream and this arm's node is its consumer, so it
    //    lands by the same TYPE rule as a `-> T` stage's value — one unfilled
    //    slot of matching type, or KORU092/093 saying why not. An arm the author
    //    DID bind is untouched: that name entered scope in phase A and fills by
    //    pun, which is 210_157's spelling. Pins: 210_191, 210_192.
    const effective_thread: ?Thread = thread orelse blk: {
        const pt = payload_type orelse {
            // A RECORD payload has no single type to thread, but a consumer
            // may take one of its fields by type — the store give-back
            // (690_094): `| full |> free()` threads `label` when free's
            // parameter is a string and the give-back record carries one.
            if (cont.binding != null or cont.destructure.len > 0) break :blk null;
            const flds = payload_fields orelse break :blk null;
            break :blk Thread{ .holder = .{ .payload = cont }, .type = "", .fields = flds, .writing_mod = payload_mod };
        };
        if (cont.binding != null or cont.destructure.len > 0) break :blk null;
        break :blk Thread{ .holder = .{ .payload = cont }, .type = pt, .writing_mod = payload_mod };
    };
    if (effective_thread) |th| {
        if (cont.node) |*node| {
            if (node.* == .invocation) {
                // An impl flow's marker head (`~t =`, args=[]) is a
                // declaration entry, not a call site — thread-filling it
                // reports KORU092 on params the impl receives via
                // __koru_event_input (toolchain-gaps 16).
                if (!skip_head_thread_fill) {
                    if (table.getEventInfo(node.invocation.path)) |info| {
                        try bindThreadIntoStep(allocator, node, info, th, counter, cont.location, ctx, reporter);
                    }
                }
            }
        }
    }

    // Phase B: return bind (`producer(): x`) and destructured return
    //    (`producer(): { a, b }`) — produced BY cont.node, so added to scope only
    //    AFTER its own fill above, never punning into the very invocation that
    //    produces them. The producer's declared return type rides with a return
    //    bind so a downstream pun can tell a transform result struct (SiteResult)
    //    from a plain scalar.
    if (cont.node) |node| {
        if (node == .invocation) {
            const producer_info: ?EventInfo = table.getEventInfo(node.invocation.path);
            const producer_ret: ?[]const u8 = if (producer_info) |info| info.return_type else null;
            const producer_phantom: ?[]const u8 = if (producer_info) |info| info.return_phantom else null;
            const producer_mod: type_identity.ModuleId = if (producer_info) |info| punModOf(ctx, info) else ctx.current_mod;
            if (node.invocation.return_binding) |rb| {
                if (!std.mem.eql(u8, rb, "_") and !scopeHas(scope.items, rb)) {
                    // The bound name's TYPE carries the declared phantom —
                    // `f(): x` yields `*T<state!>`, not bare `*T`, or a
                    // downstream pun into a qualified param is refused.
                    // `producer_ret` itself stays bare: it exists so a
                    // transform result (SiteResult) can be told from a scalar.
                    const bound_type: ?[]const u8 = if (producer_ret) |rt| blk: {
                        break :blk if (producer_phantom) |rp|
                            std.fmt.allocPrint(allocator, "{s}<{s}>", .{ rt, rp }) catch unreachable
                        else
                            rt;
                    } else null;
                    try scope.append(allocator, .{ .name = rb, .type = bound_type, .producer_ret = producer_ret, .writing_mod = producer_mod });
                }
            }
            for (node.invocation.return_destructure) |df| {
                if (!scopeHas(scope.items, df.name)) {
                    // A destructured field's own type is not resolved here, and an
                    // unknown type is never a candidate.
                    try scope.append(allocator, .{ .name = df.name, .type = null, .producer_ret = null });
                }
            }
        }
    }

    // The thread this node hands on. Only an unnamed `|>` step receives it —
    // a branch arm, a guarded arm and an effect arm are not the chain.
    const downstream: ?Thread = if (cont.node) |*node| threadProducedBy(allocator, table, node, ctx) else null;

    // The event whose branches this node's children are arms OF — the source of
    // each child's payload type, resolved here because only the parent knows
    // which event declared the arm.
    const arm_source: ?EventInfo = if (cont.node) |*node|
        (if (node.* == .invocation) table.getEventInfo(node.invocation.path) else null)
    else
        null;

    for (@constCast(cont.continuations)) |*child| {
        const passed: ?Thread = if (downstream != null and isUnnamedStep(child)) downstream else null;
        const child_payload: ?[]const u8 = blk: {
            if (arm_source) |info| {
                if (armPayloadType(allocator, info, child.branch)) |pt| break :blk pt;
            }
            // A STORE-SYNTHESIZED arm (690_107/109): its branch lives on an
            // event `create` synthesizes after this Stage-A pass, so the event
            // table cannot type it — but the store declaration the invocation
            // carries can (the drain's single owned column).
            if (cont.node) |*node| {
                if (node.* == .invocation) {
                    if (storeSynthPayloadType(allocator, &node.invocation, child.branch)) |pt| break :blk pt;
                }
            }
            break :blk null;
        };
        // A RECORD payload's fields (690_094): the give-back `| full` on an
        // owned store carries the row record, and an unbound arm threads the
        // field a consumer's parameter matches.
        const child_fields: ?[]const PayloadField = blk: {
            if (child_payload != null) break :blk null;
            if (cont.node) |*node| {
                if (node.* == .invocation) {
                    if (storeSynthPayloadFields(allocator, items, &node.invocation, child.branch)) |flds| break :blk flds;
                }
            }
            break :blk null;
        };
        const child_payload_mod = if (arm_source) |info| punModOf(ctx, info) else ctx.current_mod;
        try punContinuationBinding(allocator, table, items, child, scope, counter, passed, child_payload, child_fields, child_payload_mod, false, ctx, reporter);
    }

    scope.shrinkRetainingCapacity(scope_mark);
}

// ============================================================================
// Chain threading by pun (210_172)
// ============================================================================
//
// A chain step that PUNS the chain head's own `: bind` name reads the RUNNING
// value, not the head's literal — `seed(): n |> bump(n) |> bump(n)` means the
// batch as it moves down the chain (each `bump(n)` takes the running n and its
// result is the next n), not "call bump three times, all on the seed value".
// This is the unnamed twin of the explicit mid-chain thread the corpus already
// spells with a bind on every step (`: t |> add(tx: t) |> add(tx: t)`) — the
// ruling (Lars 2026-07-27) is that the explicit binds are noise the language
// should not require.
//
// It desugars to exactly that explicit form, which the emitter already lowers:
// a producing step that a later step references gets a synthesized holder bind
// (`__thread_pun{N}`), the punned arg (and any `{{ ... }}` interpolation of the
// running name) is pointed at the previous holder, and the running value
// advances. `seed(): n |> bump(n) |> bump(n) |> print("{{ n:d }}")` becomes:
//
//   const n = seed();
//   const __thread_pun0 = bump(.{ .n = n });
//   const __thread_pun1 = bump(.{ .n = __thread_pun0 });
//   print("{{ __thread_pun1:d }}");
//
// Style of the point-free thread (binds by TYPE): a holder is minted only when
// a later step actually references the running value, so a thread nobody reads
// never invents a dead local for the unused-const wall to trip over.
//
// Scope: ONLY fires when a step's arg is a genuine PUN of the head bind name
// (`had_explicit_label == false`, value == the name). A reference like
// `offset-momentum(bodies: b[0..])` names field `bodies` with an expression —
// not a pun — so `b` keeps meaning the head bind and the step does not thread
// (the n-body shootouts rely on that).

/// Entry point: thread chains by pun, in place. Runs after desugarBindingPuns
/// so the punned args it synthesizes are already materialized.
pub fn desugarChainPunThreading(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, punThreadItems);
}

/// One traversal for both callers: `pun = true` mints the running-value
/// holders first (desugarChainPunThreading); `pun = false` audits only
/// (the elaborate segment's post-resolution pass). Either way the dead
/// produce check sees the bindings that stage's thread passes left.
fn chainThreadItems(
    comptime pun: bool,
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| {
                if (pun) try threadFlowChain(allocator, table, flow, counter);
                try auditDeadThreads(allocator, table, &flow.body, reporter);
            },
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    if (pun) try threadFlowChain(allocator, table, flow, counter);
                    try auditDeadThreads(allocator, table, &flow.body, reporter);
                }
            },
            .module_decl => |*module| try chainThreadItems(pun, allocator, table, module.items, counter, reporter),
            else => {},
        }
    }
}

fn punThreadItems(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    try chainThreadItems(true, allocator, table, items, counter, reporter);
}

/// Entry point: audit only — no minting. The bootstrap segment runs this
/// inside desugarChainPunThreading and defers any chain whose step names it
/// cannot resolve (a `[with]` scope re-qualifies them one segment later);
/// the elaborate segment calls this directly after resolve-with-scopes has
/// run, where every callee is visible and the deferred verdict is final.
pub fn auditDeadThreadsInProgram(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, auditDeadThreadItems);
}

fn auditDeadThreadItems(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    try chainThreadItems(false, allocator, table, items, counter, reporter);
}

/// The dead-produce audit (210_322). Runs after BOTH thread passes — the
/// by-type election (which mints `__thread{N}` when a step takes the value)
/// and the running-value pun advance above (which mints `__thread_pun{N}`) —
/// so a produce that still has no binding here is one nothing could reach:
/// it was computed, handed `|>`-ward, taken by nobody, and cannot ever be
/// named. The conveyor lost its cargo in silence — the same defect family as
/// a scope-fill stealing the thread's slot — so it refuses in KORU092 like
/// any other no-destination.
///
/// A produce survives unnamed only where it legitimately can:
///   - at the chain's END — the last step is a call for its effect, no `|>`
///     follows, nothing was promised a value;
///   - author-handled — bound (`: s`), destructured, or deliberately
///     discarded (`: _`), all of which give it a name;
///   - UNION-consumed — a `T | err` produce is eaten by its arms, not offered
///     to the scalar election (union branches, not `return_type`).
/// A guarded or bound child (`| cond =>`, `| ok v`) is not an unnamed step —
/// the thread is only ever offered to unnamed ones — so the audit fires only
/// where the offer existed and the value still died.
fn auditDeadThreads(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *const ast.Continuation,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    if (cont.node) |n| {
        if (n == .invocation) {
            const inv = &n.invocation;
            var offered = false;
            var decidable = true;
            for (cont.continuations) |*child| {
                if (!isUnnamedStep(child)) continue;
                offered = true;
                // A callee this stage cannot resolve — a `[with]`-scoped bare
                // name before resolve-with-scopes re-qualifies it — was never
                // offered the thread, so "nowhere to land" is not decidable
                // yet. The elaborate segment's audit sees it resolved.
                if (table.getEventInfo(child.node.?.invocation.path) == null) {
                    decidable = false;
                }
            }
            if (offered and decidable and produceDiedUnnamed(table, inv)) {
                const info = table.getEventInfo(inv.path).?;
                try reporter.addErrorAtLocationWithHint(
                    .KORU092,
                    cont.location,
                    "the {s} produced by '{s}' has nowhere to land — every parameter downstream that could take it is already written",
                    .{ info.return_type.?, eventLeafName(info) },
                    "bind the produce at the call (`{s}(...): name`), leave the slot that should take it unfilled so the thread elects it, or drop the value at its source with `: _`. An unnamed produce cannot be referenced; `|>` forwards it or refuses.",
                    .{eventLeafName(info)},
                );
            }
        }
    }
    for (@constCast(cont.continuations)) |*child| {
        try auditDeadThreads(allocator, table, child, reporter);
    }
}

/// True when this invocation produces a real threadable value nobody kept:
/// declared `-> T`, no return binding of any kind (name, `_`, minted holder,
/// pun-advance holder), no destructure, and not a union the arms consume.
fn produceDiedUnnamed(table: *SymbolTable, inv: *const ast.Invocation) bool {
    if (inv.return_binding != null) return false;
    if (inv.return_destructure.len > 0) return false;
    const info = table.getEventInfo(inv.path) orelse return false;
    if (info.input_is_compiler_supplied) return false;
    if (info.branches.len > 0) return false;
    const rt = info.return_type orelse return false;
    if (isTransformResultReturn(rt)) return false;
    return true;
}

/// Whether a chain step's invocation produces a runtime value that can continue
/// the thread. A `[transform]` (compiler-supplied input, `-> SiteResult`) is a
/// compile-time rewrite instruction, not a value — mirroring the terminus and
/// thread passes' `isTransformResultReturn` / `input_is_compiler_supplied`.
fn stepThreadProduces(table: *SymbolTable, inv: *const ast.Invocation) bool {
    const info = table.getEventInfo(inv.path) orelse return false;
    if (info.input_is_compiler_supplied) return false;
    const rt = info.return_type orelse return false;
    if (isTransformResultReturn(rt)) return false;
    return true;
}

/// True when a step's args genuinely reference `name` as the running value:
/// a punned arg (unlabelled, name==value==`name`) or a `{{ … }}` interpolation
/// whose placeholder variable is `name`. Used to decide whether a producing
/// step needs a minted holder.
fn stepReferencesRunningName(args: []const ast.Arg, name: []const u8) bool {
    for (args) |arg| {
        if (!arg.had_explicit_label and std.mem.eql(u8, arg.name, name) and
            std.mem.eql(u8, arg.value, name))
        {
            return true;
        }
        if (interpolationReferences(arg.value, name)) return true;
    }
    return false;
}

/// Does `text` contain a `{{ … }}` interpolation whose placeholder variable is
/// `name`? Token-bounded: the whole trimmed variable token before any `:`
/// format specifier must equal `name`, so `{{ n:x }}` matches `n` but
/// `{{ n_2:x }}` and `{{ length:x }}` do not.
fn interpolationReferences(text: []const u8, name: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (i + 1 < text.len and text[i] == '{' and text[i + 1] == '{') {
            const inner_start = i + 2;
            if (std.mem.indexOfPos(u8, text, inner_start, "}}")) |close| {
                var inner = std.mem.trim(u8, text[inner_start..close], " \t");
                if (std.mem.indexOfScalar(u8, inner, ':')) |colon| {
                    inner = std.mem.trim(u8, inner[0..colon], " \t");
                }
                if (std.mem.eql(u8, inner, name)) return true;
                i = close + 2;
                continue;
            }
        }
        i += 1;
    }
    return false;
}

/// Rewrite every reference to the running name within one step's args to the
/// current holder: punned arg value → holder, and `{{ name:spec }}` →
/// `{{ holder:spec }}`. Only runs once threading is confirmed, so `name` here
/// IS the running value by ruling. Allocates fresh strings (arena); the old
/// arg strings are left for the parse allocator to reclaim.
fn rewriteStepReferences(allocator: std.mem.Allocator, args: []const ast.Arg, name: []const u8, running: []const u8) !void {
    const mut = @constCast(args);
    for (mut) |*arg| {
        if (!arg.had_explicit_label and std.mem.eql(u8, arg.name, name) and
            std.mem.eql(u8, arg.value, name))
        {
            arg.value = try allocator.dupe(u8, running);
            // The stale parse of the ORIGINAL text must not survive the
            // rewrite — downstream re-parses from text.
            arg.parsed_expression = null;
        } else if (std.mem.indexOf(u8, arg.value, "{{") != null) {
            try rewriteArgInterpolations(allocator, arg, name, running);
        }
    }
}

/// Rewrite `{{ name }}` interpolations in `arg.value` — and in
/// `expression_value.text`, the string a comptime transform (std/io print)
/// actually binds its Expression parameter from. Rewrite both, or the print
/// still renders the stale `{{ name }}`.
fn rewriteArgInterpolations(allocator: std.mem.Allocator, arg: *ast.Arg, name: []const u8, replacement: []const u8) !void {
    const rewritten = try rewriteInterpolations(allocator, arg.value, name, replacement);
    if (rewritten.ptr != arg.value.ptr) {
        arg.value = rewritten;
        // The stale parse of the ORIGINAL text must not survive the
        // rewrite — downstream re-parses from text.
        arg.parsed_expression = null;
    }
    if (arg.expression_value) |ev| {
        const ev_mut = @constCast(ev);
        const ev_rewritten = try rewriteInterpolations(allocator, ev_mut.text, name, replacement);
        if (ev_rewritten.ptr != ev_mut.text.ptr) ev_mut.text = ev_rewritten;
    }
}

/// Rewrite `{{ name:spec }}` → `{{ running:spec }}` in a string; returns the
/// input unchanged when nothing matched (same pointer).
fn rewriteInterpolations(allocator: std.mem.Allocator, text: []const u8, name: []const u8, running: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var i: usize = 0;
    var changed = false;
    while (i < text.len) {
        if (i + 1 < text.len and text[i] == '{' and text[i + 1] == '{') {
            const inner_start = i + 2;
            if (std.mem.indexOfPos(u8, text, inner_start, "}}")) |close| {
                var inner = std.mem.trim(u8, text[inner_start..close], " \t");
                const spec = if (std.mem.indexOfScalar(u8, inner, ':')) |colon| inner[colon..] else "";
                if (spec.len > 0) inner = std.mem.trim(u8, inner[0 .. inner.len - spec.len], " \t");
                if (std.mem.eql(u8, inner, name)) {
                    try out.appendSlice(allocator, "{{ ");
                    try out.appendSlice(allocator, running);
                    try out.appendSlice(allocator, spec);
                    try out.appendSlice(allocator, " }}");
                    changed = true;
                    i = close + 2;
                    continue;
                }
                try out.appendSlice(allocator, text[i .. close + 2]);
                i = close + 2;
                continue;
            }
        }
        try out.append(allocator, text[i]);
        i += 1;
    }
    if (!changed) return text;
    return out.toOwnedSlice(allocator);
}

fn threadFlowChain(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    flow: *ast.Flow,
    counter: *usize,
) std.mem.Allocator.Error!void {
    // Inline bodies are emitted verbatim; there is no chain to read.
    if (flow.inline_body != null) return;

    const head_node = flow.body.node orelse return;
    if (head_node != .invocation) return;
    const head_inv = flow.body.node.?.invocation;
    const head_rb = head_inv.return_binding orelse return;
    // A `_` (or `_`-prefixed synthetic) bind is an explicit discard, not a name.
    if (head_rb.len == 0 or head_rb[0] == '_') return;

    // Collect the linear chain of unnamed steps.
    var steps: std.ArrayList(*ast.Invocation) = .empty;
    defer steps.deinit(allocator);
    var cur: *ast.Continuation = &flow.body;
    while (cur.continuations.len == 1 and isUnnamedStep(&cur.continuations[0])) {
        const sc = @constCast(&cur.continuations[0]);
        try steps.append(allocator, &sc.node.?.invocation);
        cur = sc;
    }
    if (steps.items.len == 0) return;

    // Fire only when some ANONYMOUS step (no `: bind` of its own) puns the head
    // bind name — that is what declares the RUNNING-value reading. A step that
    // carries its own `: n` rebind is the explicit spelling (210_173's shadowing
    // wall must keep firing, so the pass leaves it and its args untouched).
    var any_pun = false;
    for (steps.items) |inv| {
        if (inv.return_binding == null and stepReferencesRunningName(inv.args, head_rb)) {
            any_pun = true;
            break;
        }
    }
    if (!any_pun) return;

    var running = head_rb;
    for (steps.items, 0..) |inv, i| {
        // An explicit `: bind` step is the author's own thread — never rewrite
        // it, never mint over it. It is not the running value this pass owns.
        if (inv.return_binding != null) continue;

        // 1. This step consumes the CURRENT running value: point every
        //    reference to the running name at it.
        try rewriteStepReferences(allocator, inv.args, head_rb, running);

        // 2. If this step produces a value that a LATER step still reads, mint a
        //    fresh holder and advance the running value to it.
        if (!stepThreadProduces(table, inv)) continue;
        var later_ref = false;
        for (steps.items[i + 1 ..]) |later_inv| {
            if (later_inv.return_binding == null and stepReferencesRunningName(later_inv.args, head_rb)) {
                later_ref = true;
                break;
            }
        }
        if (!later_ref) continue;
        running = try std.fmt.allocPrint(allocator, "__thread_pun{d}", .{counter.*});
        counter.* += 1;
        inv.return_binding = running;
    }
}

// ----------------------------------------------------------------------------
// Same-base-type continuation: a consumed handle advances its binding in place
// ----------------------------------------------------------------------------
//
// A tor that consumes `*T<!s>` and re-mints `*T<s'!>` selects the SAME entity
// with a new state — raylib's `window.activate`, a db `exec` that re-tags in
// place. Today the caller must spend the old binding and re-bind the result
// under a new name, a rebind that carries no information. The rule: when a
// consuming call's SOLE same-based-typed output is unnamed, the consumed input
// binding continues — later references to the old name mean the new value.
//
// This pass realizes the rule by rewriting the call into the explicit-bind form
// the emitter already lowers (`advance(h): __cont0 |> close(__cont0)`), so no
// checker or emitter change is needed: downstream is exactly the hand-written
// spelling, which already compiles and runs (probe in 336_007).
//
// Regression-safe by construction: it fires ONLY when a consumed binding is
// referenced again after the call, which today is always KORU030 (a spent
// binding). A currently-green program never references a spent binding, so it
// is never touched. The ambiguity guard (two same-typed handles consumed, one
// minted) declines, leaving KORU030 to fire — 336_011.
//
// Boundaries: a BORROW (no `!`) is not consumed, so it is never a candidate; a
// consume with no matching output spends the binding (nothing to continue).

/// One consumed input found at a call site: the name the caller bound it to and
/// the phantom-stripped base type it carries.
const ConsumedInput = struct {
    field_name: []const u8,
    binding: []const u8,
    base_type: []const u8,
};

/// A binding we can follow by name. A compound argument (`.get()`, `a.b`) names
/// no slot to continue, so it is not a candidate.
fn isPlainIdentifier(text: []const u8) bool {
    if (text.len == 0) return false;
    if (!(std.ascii.isAlphabetic(text[0]) or text[0] == '_')) return false;
    for (text[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

/// An ISSUED obligation: trailing `!` (`active!`). A consume prefix (`!open`) is
/// the input side; only an issue is a value the caller can continue.
fn outputIssues(phantom: []const u8) bool {
    return phantom.len > 0 and phantom[phantom.len - 1] == '!';
}

fn findArgByParam(args: []const ast.Arg, param: []const u8) ?ast.Arg {
    for (args) |a| {
        if (std.mem.eql(u8, a.name, param)) return a;
    }
    return null;
}

/// Entry point: continue a consumed same-based-typed binding in place. Runs last
/// among the Stage-A desugars so it sees the most-resolved tree.
pub fn desugarHandleContinuation(
    allocator: std.mem.Allocator,
    program: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    try runDesugar(allocator, program, reporter, handleContinuationItems);
}

fn handleContinuationItems(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    items: []const ast.Item,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    for (@constCast(items)) |*item| {
        switch (item.*) {
            .flow => |*flow| try handleContinuationChain(allocator, table, &flow.body, counter, reporter),
            .proc_decl => |*proc| {
                for (@constCast(proc.inline_flows)) |*flow| {
                    try handleContinuationChain(allocator, table, &flow.body, counter, reporter);
                }
            },
            .module_decl => |*module| try handleContinuationItems(allocator, table, module.items, counter, reporter),
            else => {},
        }
    }
}

fn handleContinuationChain(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *ast.Continuation,
    counter: *usize,
    reporter: *errors_mod.ErrorReporter,
) std.mem.Allocator.Error!void {
    if (cont.node) |*node| {
        if (node.* == .invocation) {
            try tryContinuationAt(allocator, table, cont, &node.invocation, counter);
        }
    }
    for (@constCast(cont.continuations)) |*child| {
        try handleContinuationChain(allocator, table, child, counter, reporter);
    }
}

fn tryContinuationAt(
    allocator: std.mem.Allocator,
    table: *SymbolTable,
    cont: *ast.Continuation,
    inv: *ast.Invocation,
    counter: *usize,
) std.mem.Allocator.Error!void {
    const info = table.getEventInfo(inv.path) orelse return;

    var consumed = try std.ArrayList(ConsumedInput).initCapacity(allocator, 2);
    defer consumed.deinit(allocator);
    for (info.input.fields) |f| {
        const ph = f.phantom orelse continue;
        if (ph.len == 0 or ph[0] != '!') continue;
        const a = findArgByParam(inv.args, f.name) orelse continue;
        const b = std.mem.trim(u8, a.value, " \t\n\r");
        if (!isPlainIdentifier(b)) continue;
        try consumed.append(allocator, .{ .field_name = f.name, .binding = b, .base_type = f.type });
    }
    if (consumed.items.len == 0) return;

    // Arrow form: the continued value is the invocation's bare return.
    if (info.return_type) |rt| {
        const rp = info.return_phantom orelse "";
        if (outputIssues(rp) and inv.return_binding == null) {
            const out_base = std.mem.trim(u8, rt, " \t");
            var match: ?ConsumedInput = null;
            var count: usize = 0;
            for (consumed.items) |c| {
                if (std.mem.eql(u8, c.base_type, out_base)) {
                    match = c;
                    count += 1;
                }
            }
            if (count == 1) {
                const c = match.?;
                if (contListReferencesName(cont.continuations, c.binding)) {
                    const fresh = try std.fmt.allocPrint(allocator, "__cont{d}", .{counter.*});
                    counter.* += 1;
                    inv.return_binding = fresh;
                    try rewriteContListName(allocator, cont.continuations, c.binding, fresh);
                    return;
                }
            }
        }
    }

    // Branch form: each named arm re-mints on its own payload.
    for (@constCast(cont.continuations)) |*arm| {
        if (arm.branch.len == 0) continue;
        const br = branchNamed(info, arm.branch) orelse continue;
        if (br.payload.is_wildcard or br.payload.fields.len == 0) continue;
        try tryArmContinuation(allocator, arm, br, consumed.items, counter);
    }
}

fn tryArmContinuation(
    allocator: std.mem.Allocator,
    arm: *ast.Continuation,
    br: ast.Branch,
    consumed: []const ConsumedInput,
    counter: *usize,
) std.mem.Allocator.Error!void {
    const fields = br.payload.fields;
    const identity = fields.len == 1 and std.mem.eql(u8, fields[0].name, "__type_ref");

    if (identity) {
        const fld = fields[0];
        if (!outputIssues(fld.phantom orelse "")) return;
        if (arm.binding != null and !std.mem.eql(u8, arm.binding.?, "_")) return;
        var match: ?ConsumedInput = null;
        var count: usize = 0;
        for (consumed) |c| {
            if (std.mem.eql(u8, c.base_type, fld.type)) {
                match = c;
                count += 1;
            }
        }
        if (count != 1) return;
        const c = match.?;
        if (!contReferencesName(arm, c.binding)) return;
        const fresh = try std.fmt.allocPrint(allocator, "__cont{d}", .{counter.*});
        counter.* += 1;
        arm.binding = fresh;
        try rewriteContName(allocator, arm, c.binding, fresh);
        return;
    }

    // Named payload: the field whose NAME matches the consumed input's field
    // name continues that input — reached through the record binding (`p.h`).
    for (fields) |fld| {
        if (!outputIssues(fld.phantom orelse "")) continue;
        for (consumed) |c| {
            if (!std.mem.eql(u8, fld.name, c.field_name)) continue;
            if (!std.mem.eql(u8, fld.type, c.base_type)) continue;
            if (!contReferencesName(arm, c.binding)) continue;
            const recv = arm.binding orelse continue;
            if (std.mem.eql(u8, recv, "_")) continue;
            const target = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ recv, fld.name });
            try rewriteContName(allocator, arm, c.binding, target);
            return;
        }
    }
}

fn contListReferencesName(conts: []const ast.Continuation, name: []const u8) bool {
    for (conts) |c| {
        if (contReferencesName(&c, name)) return true;
    }
    return false;
}

fn contReferencesName(cont: *const ast.Continuation, name: []const u8) bool {
    if (cont.node) |node| {
        if (nodeReferencesName(&node, name)) return true;
    }
    return contListReferencesName(cont.continuations, name);
}

fn nodeReferencesName(node: *const ast.Node, name: []const u8) bool {
    switch (node.*) {
        .invocation => |inv| return argsReferenceName(inv.args, name),
        .label_with_invocation => |lwi| return argsReferenceName(lwi.invocation.args, name),
        .label_jump => |lj| return argsReferenceName(lj.args, name),
        .branch_constructor => |bc| {
            if (bc.plain_value) |pv| {
                if (textReferencesName(pv, name)) return true;
            }
            for (bc.fields) |fld| {
                if (fld.expression_str) |es| {
                    if (textReferencesName(es, name)) return true;
                }
            }
            return false;
        },
        .expression => |code| return textReferencesName(code, name),
        else => return false,
    }
}

fn argsReferenceName(args: []const ast.Arg, name: []const u8) bool {
    for (args) |a| {
        if (textReferencesName(a.value, name)) return true;
    }
    return false;
}

fn textReferencesName(text: []const u8, name: []const u8) bool {
    if (std.mem.eql(u8, std.mem.trim(u8, text, " \t\n\r"), name)) return true;
    return interpolationReferences(text, name);
}

fn rewriteContListName(
    allocator: std.mem.Allocator,
    conts: []const ast.Continuation,
    name: []const u8,
    target: []const u8,
) std.mem.Allocator.Error!void {
    for (@constCast(conts)) |*c| {
        try rewriteContName(allocator, c, name, target);
    }
}

fn rewriteContName(
    allocator: std.mem.Allocator,
    cont: *ast.Continuation,
    name: []const u8,
    target: []const u8,
) std.mem.Allocator.Error!void {
    if (cont.node) |*node| {
        try rewriteNodeName(allocator, node, name, target);
    }
    for (@constCast(cont.continuations)) |*child| {
        try rewriteContName(allocator, child, name, target);
    }
}

fn rewriteNodeName(
    allocator: std.mem.Allocator,
    node: *ast.Node,
    name: []const u8,
    target: []const u8,
) std.mem.Allocator.Error!void {
    switch (node.*) {
        .invocation => |*inv| try rewriteArgsName(allocator, inv.args, name, target),
        .label_with_invocation => |*lwi| try rewriteArgsName(allocator, lwi.invocation.args, name, target),
        .label_jump => |*lj| try rewriteArgsName(allocator, lj.args, name, target),
        .branch_constructor => |*bc| {
            if (bc.plain_value) |pv| {
                if (std.mem.eql(u8, std.mem.trim(u8, pv, " \t\n\r"), name)) {
                    bc.plain_value = try allocator.dupe(u8, target);
                }
            }
            for (@constCast(bc.fields)) |*fld| {
                if (fld.expression_str) |es| {
                    if (std.mem.eql(u8, std.mem.trim(u8, es, " \t\n\r"), name)) {
                        fld.expression_str = try allocator.dupe(u8, target);
                        // Stale parse of the ORIGINAL text must not survive —
                        // downstream re-parses from text.
                        fld.expression = null;
                    }
                }
            }
        },
        .expression => |code| {
            if (std.mem.eql(u8, std.mem.trim(u8, code, " \t\n\r"), name)) {
                node.* = .{ .expression = try allocator.dupe(u8, target) };
            }
        },
        else => {},
    }
}

fn rewriteArgsName(
    allocator: std.mem.Allocator,
    args: []const ast.Arg,
    name: []const u8,
    target: []const u8,
) std.mem.Allocator.Error!void {
    for (@constCast(args)) |*a| {
        const v = std.mem.trim(u8, a.value, " \t\n\r");
        if (std.mem.eql(u8, v, name)) {
            a.value = try allocator.dupe(u8, target);
            // The stale parse of the ORIGINAL text must not survive the
            // rewrite — downstream re-parses from text.
            a.parsed_expression = null;
        } else if (std.mem.indexOf(u8, a.value, "{{") != null) {
            try rewriteArgInterpolations(allocator, a, name, target);
        }
    }
}

/// Replace an event invocation with its proc implementation inline
pub fn inlineEvent(ctx: *TransformContext, invocation: *ast.Invocation, proc: *ast.ProcDecl) !void {
    // This is a complex transformation that would:
    // 1. Parse the proc body to extract the Zig code
    // 2. Replace parameter references (e.field) with invocation arguments
    // 3. Convert return statements to appropriate continuations
    // 4. Insert the transformed code at the invocation site

    // For now, this is a placeholder for the actual implementation
    _ = ctx;
    _ = invocation;
    _ = proc;

    // TODO: Implement actual inlining logic
}

// ============================================================================
// INVARIANT HOIST — a loop-invariant prefix of a `for ! each` body lifts out
// of the loop.
//
//   for(0..n) ! each _ |> make(13): t |> check(t): c |> free-tree(t): _
//                     |> captured { acc: g.acc + c }
//
// becomes
//
//   make(13): t |> check(t): c |> for(0..n) ! each _ |> captured {...}
//   | done |> free-tree(t)
//
// The ruling: a step hoists when it does not mention the item or `__it`,
// produces a binding, and its callee is hoist-clean — a same-module tor whose
// reachable calls are all clean (no store/captured/io writes), or a mint
// (`-> *T<owned!>` — a fresh owned allocation runs once legally). Invariant
// steps consuming `<!owned>` bindings the prefix produced move to the loop's
// `| done` arm and run once. The first non-hoistable step ends the prefix.
// The hoisted prefix speculates once on empty ranges — legal because every
// hoisted step is net-pure (fresh mints + pure reads only).
// ============================================================================

const HoistVerdict = enum { clean, dirty, visiting };

/// Identifier-boundary mention of `name` inside `text` — the same boundary
/// rule the parallel cell retarget applies when it renames a write.
fn textMentionsName(text: []const u8, name: []const u8) bool {
    if (name.len == 0) return false;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text, i, name)) |j| {
        const left_ok = j == 0 or !(std.ascii.isAlphanumeric(text[j - 1]) or text[j - 1] == '_');
        const after = j + name.len;
        const right_ok = after >= text.len or !(std.ascii.isAlphanumeric(text[after]) or text[after] == '_');
        if (left_ok and right_ok) return true;
        i = j + 1;
    }
    return false;
}

fn nodeMentionsName(node: ?ast.Node, name: []const u8) bool {
    const n = node orelse return false;
    switch (n) {
        .invocation => |inv| {
            for (inv.args) |a| {
                if (textMentionsName(a.value, name) or textMentionsName(a.name, name)) return true;
            }
            return false;
        },
        .label_with_invocation => |li| {
            for (li.invocation.args) |a| {
                if (textMentionsName(a.value, name) or textMentionsName(a.name, name)) return true;
            }
            return false;
        },
        .assignment => |asgn| {
            for (asgn.fields) |f| {
                if (textMentionsName(f.name, name)) return true;
                if (f.expression_str) |e| {
                    if (textMentionsName(e, name)) return true;
                }
            }
            return false;
        },
        .expression => |t| return textMentionsName(t, name),
        .inline_code => |t| return textMentionsName(t, name),
        .conditional => |cond| {
            if (textMentionsName(cond.condition, name)) return true;
            for (cond.branches) |*br| {
                for (br.body) |*bc| {
                    if (contMentionsName(bc, name)) return true;
                }
            }
            return false;
        },
        else => return false,
    }
}

fn contMentionsName(cont: *const ast.Continuation, name: []const u8) bool {
    if (cont.condition) |c| {
        if (textMentionsName(c, name)) return true;
    }
    if (nodeMentionsName(cont.node, name)) return true;
    for (cont.continuations) |*cc| {
        if (contMentionsName(cc, name)) return true;
    }
    return false;
}

const InvariantHoist = struct {
    allocator: std.mem.Allocator,
    main_module: []const u8,
    events: std.StringHashMap(*const ast.EventDecl),
    impls: std.StringHashMap(*const ast.Flow),
    memo: std.StringHashMap(HoistVerdict),
    /// Capture-cell bindings (`capture { … } ! as g`) whose `as`-arm subtree
    /// is being visited. A `captured { … }` step inside a `for ! each` body
    /// writes one of these cells PER ITERATION, so any read of the cell —
    /// `g.n` or bare `g` — is loop-variant even though it names no item.
    cells: std.ArrayList([]const u8) = .empty,

    fn init(allocator: std.mem.Allocator, main_module: []const u8) InvariantHoist {
        return .{
            .allocator = allocator,
            .main_module = main_module,
            .events = std.StringHashMap(*const ast.EventDecl).init(allocator),
            .impls = std.StringHashMap(*const ast.Flow).init(allocator),
            .memo = std.StringHashMap(HoistVerdict).init(allocator),
        };
    }

    fn lastSeg(path: ast.DottedPath) []const u8 {
        if (path.segments.len == 0) return "";
        return path.segments[path.segments.len - 1];
    }

    fn norm(self: *InvariantHoist, name: []const u8) []const u8 {
        // canonicalize_names ran already: `free-tree` decls land `free_tree`
        // while call sites keep the source spelling — compare snake-side.
        const n = self.allocator.dupe(u8, name) catch return name;
        for (n) |*c| {
            if (c.* == '-') c.* = '_';
        }
        return n;
    }

    fn buildMaps(self: *InvariantHoist, items: []const ast.Item) !void {
        for (items) |*item| {
            switch (item.*) {
                .event_decl => |*ev| try self.events.put(self.norm(lastSeg(ev.path)), ev),
                .flow => |*flow| {
                    if (flow.impl_of) |p| try self.impls.put(self.norm(lastSeg(p)), flow);
                },
                .module_decl => |*m| try self.buildMaps(m.items),
                else => {},
            }
        }
    }

    fn sameModule(self: *InvariantHoist, path: ast.DottedPath) bool {
        const q = path.module_qualifier orelse return true;
        return std.mem.eql(u8, q, self.main_module);
    }

    /// Denylist: last-segment names and qualifiers that are never hoistable.
    fn denylisted(path: ast.DottedPath) bool {
        const q = path.module_qualifier orelse "";
        if (std.mem.indexOf(u8, q, "io") != null or
            std.mem.indexOf(u8, q, "store") != null or
            std.mem.indexOf(u8, q, "grid") != null or
            std.mem.indexOf(u8, q, "field") != null) return true;
        const names = [_][]const u8{ "captured", "stored", "insert", "take", "drain", "clear", "watch", "print", "eprint", "readln", "read-lines", "command", "free" };
        const seg = lastSeg(path);
        for (names) |n| if (std.mem.eql(u8, seg, n)) return true;
        return false;
    }

    /// Is calling `name` hoist-safe? Mint returns (<owned!>) are clean;
    /// flow-impl'd tors are clean when every transitive callee is clean.
    fn isClean(self: *InvariantHoist, name: []const u8) bool {
        if (self.memo.get(name)) |v| return v == .clean;
        const decl = self.events.get(self.norm(name)) orelse {
            self.memo.put(name, .dirty) catch {};
            return false;
        };
        const impl = self.impls.get(self.norm(name)) orelse {
            // No flow body — an opaque ~proc|zig. Trusted as a mint iff the
            // tor returns <owned!>; anything else is opaque and dirty.
            const mint = if (decl.return_phantom) |p|
                std.mem.indexOf(u8, p, "owned!") != null
            else
                false;
            self.memo.put(name, if (mint) .clean else .dirty) catch {};
            return mint;
        };
        // A flow impl is inspected even when the tor returns <owned!:
        // the phantom marks the RESULT as a fresh obligation, it says
        // nothing about the body's effects — an effectful producer would
        // otherwise collapse N loop calls into 1 under the hoist.
        self.memo.put(name, .visiting) catch {};
        var clean = true;
        var calls = std.ArrayList(ast.DottedPath).initCapacity(self.allocator, 0) catch return false;
        defer calls.deinit(self.allocator);
        self.collectCalls(&impl.body, &calls) catch return false;
        for (calls.items) |p| {
            if (denylisted(p)) { clean = false; break; }
            // Before tree expansion the constructor calls std/tree:mint,
            // not the local mint-Node proc. Allow that edge only inside
            // an owned producer. Every other call still needs checking.
            if (isTreeLaneVerb(p, "mint") and
                std.mem.eql(u8, decl.return_phantom orelse "", "owned!")) continue;
            // control builtins (std.control:if/for/…) are structure, not
            // effects — their arms' calls are already in the list.
            if (p.module_qualifier) |q| {
                if (std.mem.indexOf(u8, q, "control") != null) continue;
            }
            const callee = self.norm(lastSeg(p));
            if (self.memo.get(callee) == .visiting) continue; // recursion
            if (!self.sameModule(p) or !self.isClean(callee)) { clean = false; break; }
        }
        self.memo.put(name, if (clean) .clean else .dirty) catch {};
        return clean;
    }

    fn collectCalls(self: *InvariantHoist, cont: *const ast.Continuation, out: *std.ArrayList(ast.DottedPath)) !void {
        if (cont.node) |n| {
            switch (n) {
                .invocation => |inv| try out.append(self.allocator, inv.path),
                .label_with_invocation => |li| try out.append(self.allocator, li.invocation.path),
                else => {},
            }
        }
        for (cont.continuations) |*c| try self.collectCalls(c, out);
    }

    fn argMentions(args: []const ast.Arg, needle: []const u8) bool {
        if (needle.len == 0) return false;
        for (args) |a| {
            if (std.mem.indexOf(u8, a.value, needle) != null) return true;
            if (std.mem.indexOf(u8, a.name, needle) != null) return true;
        }
        return false;
    }

    /// Every `<!owned>` arg on a lifted step must be bound by an earlier
    /// lifted step. A consumer of an obligation owned OUTSIDE the loop is not
    /// hoistable — relocating the consume launders the KORU032 refusal the
    /// in-scope spelling must earn (330_082's `take(h: h0)`).
    fn ownedArgsLifted(self: *InvariantHoist, inv: *const ast.Invocation, bound: *const std.StringHashMap(void)) bool {
        const decl = self.events.get(self.norm(lastSeg(inv.path))) orelse return true;
        for (decl.input.fields) |f| {
            const ph = f.phantom orelse continue;
            if (std.mem.indexOf(u8, ph, "!owned") == null) continue;
            var matched = false;
            for (inv.args) |a| {
                if (a.name.len > 0 and !std.mem.eql(u8, a.name, f.name)) continue;
                matched = true;
                if (!bound.contains(a.value)) return false;
            }
            if (!matched) return false;
        }
        return true;
    }

    /// `std/<lane>:<verb>` — the qualified-lane check shared by the hoist's
    /// lane-aware classifications (dispose as consume, fold as clean value).
    fn isTreeLaneVerb(path: ast.DottedPath, name: []const u8) bool {
        if (path.segments.len != 1 or !std.mem.eql(u8, path.segments[0], name)) return false;
        const mq = path.module_qualifier orelse return false;
        return std.mem.eql(u8, mq, "std.tree") or std.mem.eql(u8, mq, "std/tree");
    }

    /// `| node`/`| null` on a `std/tree:fold` site are the lane's own
    /// vocabulary — the transform consumes them, they are not control flow.
    /// Any other named arm still forbids the hoist.
    fn foldArmVocab(inv: *const ast.Invocation, branch: []const u8) bool {
        return isTreeLaneVerb(inv.path, "fold") and
            (std.mem.eql(u8, branch, "node") or std.mem.eql(u8, branch, "null"));
    }

    /// The arm expressions are the fold's args-in-disguise — `| node n ->
    /// n.f + item` reads the loop item and is variant even when `fold`'s
    /// args don't mention it.
    fn foldArmsMention(w: *const ast.Continuation, item: []const u8) bool {
        for (w.continuations) |cc| {
            if (cc.branch.len == 0) continue;
            if (!std.mem.eql(u8, cc.branch, "node") and !std.mem.eql(u8, cc.branch, "null")) continue;
            if (cc.node) |cn| {
                const txt = switch (cn) {
                    .expression => |e| e,
                    else => continue,
                };
                if (std.mem.indexOf(u8, txt, "__it") != null) return true;
                if (!std.mem.eql(u8, item, "_") and std.mem.indexOf(u8, txt, item) != null) return true;
            }
        }
        return false;
    }

    /// The continuations a hoisted wrapper keeps: its named arms (fold's
    /// node/null vocabulary — any other named arm never reaches here) plus
    /// the splice-supplied `next` chain link.
    fn namedPlusNext(self: *InvariantHoist, w: *const ast.Continuation, next: ast.Continuation) ![]ast.Continuation {
        var n: usize = 0;
        for (w.continuations) |cc| {
            if (cc.branch.len != 0) n += 1;
        }
        const out = try self.allocator.alloc(ast.Continuation, n + 1);
        var k: usize = 0;
        for (w.continuations) |cc| {
            if (cc.branch.len != 0) {
                out[k] = cc;
                k += 1;
            }
        }
        out[n] = next;
        return out;
    }

    /// Does this step consume a `<!owned>` param bound to a hoisted name?
    /// Match by value: a bare `free-tree(t)` arg needn't spell the field name.
    fn isDischarge(self: *InvariantHoist, inv: *const ast.Invocation, hoisted: *std.StringHashMap(void)) bool {
        // `std/tree:dispose(t)` — the lane verb consumes the owned root it
        // names, but this pass runs BEFORE the transform expands the site to
        // `dispose-Node`, so the event lookup below sees the transform's own
        // signature (no `!owned`). The lane contract is fixed: the arg is the
        // discharged root — match by value like any other consume.
        if (isTreeLaneVerb(inv.path, "dispose")) {
            for (inv.args) |a| {
                if (hoisted.contains(a.value)) return true;
            }
            return false;
        }
        const decl = self.events.get(self.norm(lastSeg(inv.path))) orelse return false;
        var takes_owned = false;
        for (decl.input.fields) |f| {
            if (f.phantom) |p| {
                if (std.mem.indexOf(u8, p, "!owned") != null) takes_owned = true;
            }
        }
        if (!takes_owned) return false;
        for (inv.args) |a| {
            if (hoisted.contains(a.value)) return true;
        }
        return false;
    }

    fn visitCont(self: *InvariantHoist, cont: *ast.Continuation) !void {
        // Bottom-up: nested fors hoist first so outer classification sees the
        // post-rewrite body.
        //
        // Pre-order cell tracking: a `capture` invocation's `as` arm binds
        // the cell name for its whole subtree — push it while visiting that
        // arm so tryHoist can see the cell is mutable inside the loop.
        const is_capture = if (cont.node) |n| switch (n) {
            .invocation => |inv| std.mem.eql(u8, lastSeg(inv.path), "capture"),
            else => false,
        } else false;
        for (@constCast(cont.continuations)) |*c| {
            var pushed = false;
            if (is_capture and std.mem.eql(u8, c.branch, "as")) {
                if (c.binding) |b| {
                    self.cells.append(self.allocator, b) catch {};
                    pushed = true;
                }
            }
            try self.visitCont(c);
            if (pushed) _ = self.cells.pop();
        }
        const n = cont.node orelse return;
        switch (n) {
            .invocation => |inv| {
                if (std.mem.eql(u8, lastSeg(inv.path), "for")) try self.tryHoist(cont);
            },
            else => {},
        }
    }

    fn tryHoist(self: *InvariantHoist, for_cont: *ast.Continuation) !void {
        var each_cont: ?*ast.Continuation = null;
        for (@constCast(for_cont.continuations)) |*c| {
            if (c.kind == .effect and std.mem.eql(u8, c.branch, "each")) each_cont = c;
        }
        const each = each_cont orelse return;
        if (each.node == null) return;
        const item = each.binding orelse "_";

        // The each-body chain: each.node is step 0; each unnamed-branch child
        // continues it. A wrapper's own named arms forbid the hoist (v1).
        var wrappers = try std.ArrayList(*ast.Continuation).initCapacity(self.allocator, 0);
        defer wrappers.deinit(self.allocator);
        try wrappers.append(self.allocator, each);
        var cur = each;
        while (true) {
            var next: ?*ast.Continuation = null;
            for (@constCast(cur.continuations)) |*cc| {
                if (cc.branch.len == 0) { next = cc; break; }
            }
            if (next == null) break;
            try wrappers.append(self.allocator, next.?);
            cur = next.?;
        }

        var hoisted = std.StringHashMap(void).init(self.allocator);
        defer hoisted.deinit();
        // Wrappers, not bare nodes — a hoisted `std/tree:fold` must carry
        // its `| node`/`| null` arm continuations to the splice point.
        var pre = try std.ArrayList(*ast.Continuation).initCapacity(self.allocator, 0);
        defer pre.deinit(self.allocator);
        var post = try std.ArrayList(*ast.Node).initCapacity(self.allocator, 0);
        defer post.deinit(self.allocator);
        var boundary: ?usize = null;

        for (wrappers.items, 0..) |w, i| {
            const wn = w.node orelse { boundary = i; break; };
            const winv = switch (wn) {
                .invocation => |iv| iv,
                else => { boundary = i; break; },
            };
            // a hoisted step's own named arms would have to travel — refuse,
            // except `| node`/`| null` on a fold: they ARE the verb's spec,
            // consumed by the transform wherever the step lands.
            const is_fold = isTreeLaneVerb(winv.path, "fold");
            var has_arms = false;
            for (w.continuations) |cc| {
                if (cc.branch.len != 0 and !(is_fold and foldArmVocab(&winv, cc.branch))) has_arms = true;
            }
            if (i == 0) {
                // each.continuations hold step0's arms mixed with the chain —
                // an armed first step is never hoisted.
                for (each.continuations) |cc| {
                    if (cc.branch.len != 0 and !(is_fold and foldArmVocab(&winv, cc.branch))) has_arms = true;
                }
            }
            if (has_arms) { boundary = i; break; }
            // invariance: no mention of the item or __it anywhere in args;
            // for a fold the arm expressions are args too — a `| node n`
            // body that reads the loop item is variant, fold or not.
            if (argMentions(winv.args, "__it") or
                (!std.mem.eql(u8, item, "_") and argMentions(winv.args, item)) or
                (is_fold and foldArmsMention(w, item))) {
                boundary = i; break;
            }
            // A capture cell in scope is written per-iteration by any
            // `captured { … }` step in this body — reading it (`g.n`, or the
            // whole cell `g`) observes the PRE-WRITE snapshot if the step
            // hoists. Measured 2026-11-07 (320_183): `bump(x: g.n)` lifted
            // out of `for ! each` evaluated once before the loop while
            // `captured { n: r }` kept writing `g.n` inside it — every
            // iteration re-bumped 0.
            var cell_hit = false;
            for (self.cells.items) |cn| {
                if (nodeMentionsName(w.node, cn)) {
                    cell_hit = true;
                    break;
                }
            }
            if (cell_hit) { boundary = i; break; }
            if (self.isDischarge(&winv, &hoisted)) {
                try post.append(self.allocator, &w.node.?);
                continue;
            }
            // `std/tree:fold` — the lane's value verb: reads a hoisted name,
            // returns a value, clean by contract (same door dispose walks
            // from the consume side; the event lookup can't help — this pass
            // sees the transform's own signature, not the synthesized tor).
            if (is_fold and winv.return_binding != null) {
                try pre.append(self.allocator, w);
                if (winv.return_binding) |b| try hoisted.put(b, {});
                continue;
            }
            if (winv.return_binding != null and
                self.sameModule(winv.path) and
                self.isClean(self.norm(lastSeg(winv.path))) and
                self.ownedArgsLifted(&winv, &hoisted)) {
                try pre.append(self.allocator, w);
                if (winv.return_binding) |b| try hoisted.put(b, {});
                continue;
            }
            boundary = i; break;
        }
        if (pre.items.len == 0) return;

        // The surviving each body may still read hoisted names (`c` in
        // `captured { acc: g.acc + c }`). Inside a [parallel] worker fn
        // those bindings cross a namespace boundary and do not resolve —
        // stamp them on the for invocation so the template render can pass
        // them into the worker as an environment (`@hoisted-env:<name>`).
        if (boundary) |bi| {
            const bw = wrappers.items[bi];
            var env_names = try std.ArrayList([]const u8).initCapacity(self.allocator, 0);
            var hit = hoisted.keyIterator();
            while (hit.next()) |k| {
                if (nodeMentionsName(bw.node, k.*)) {
                    try env_names.append(self.allocator, k.*);
                    continue;
                }
                var seen = false;
                for (bw.continuations) |*cc| {
                    if (contMentionsName(cc, k.*)) seen = true;
                }
                if (seen) try env_names.append(self.allocator, k.*);
            }
            if (env_names.items.len > 0) {
                if (for_cont.node) |*n| {
                    if (n.* == .invocation) {
                        const inv = &n.invocation;
                        const grown = try self.allocator.alloc([]const u8, inv.marks.len + env_names.items.len);
                        @memcpy(grown[0..inv.marks.len], inv.marks);
                        for (env_names.items, 0..) |nm, i| {
                            grown[inv.marks.len + i] = try std.fmt.allocPrint(self.allocator, "@hoisted-env:{s}", .{nm});
                        }
                        inv.marks = grown;
                    }
                }
            }
        }

        // Splice: pre-steps run before the for; discharges append to `| done`.
        const for_node = for_cont.node.?;
        const old_arms = for_cont.continuations;
        var tail = try self.allocator.create(ast.Continuation);
        tail.* = .{
            .branch = "",
            .binding = null,
            .condition = null,
            .node = for_node,
            .indent = for_cont.indent,
            .continuations = old_arms,
        };
        var i = pre.items.len;
        while (i > 1) {
            i -= 1;
            const next = tail;
            tail = try self.allocator.create(ast.Continuation);
            tail.* = .{
                .branch = "",
                .binding = null,
                .condition = null,
                .node = pre.items[i].node.?,
                .indent = for_cont.indent,
                .continuations = try self.namedPlusNext(pre.items[i], next.*),
            };
            // free the intermediate heap cont — values copied, arena owns
            self.allocator.destroy(next);
        }
        const chain = try self.namedPlusNext(pre.items[0], tail.*);
        self.allocator.destroy(tail);
        for_cont.node = pre.items[0].node.?;
        for_cont.continuations = chain;

        // Remaining body: the boundary wrapper's content slides into `each`.
        if (boundary) |bi| {
            const bw = wrappers.items[bi];
            each.node = bw.node;
            each.continuations = bw.continuations;
        } else {
            each.node = null;
            each.continuations = &.{};
        }

        // Discharges append to the for's `done` arm (create it when absent).
        if (post.items.len > 0) {
            // namedPlusNext appends the anonymous successor after named arms.
            // Follow every lifted step, including folds, to reach the loop.
            var loop = for_cont;
            for (pre.items) |_| {
                loop = @constCast(&loop.continuations[loop.continuations.len - 1]);
            }
            var done_cont: ?*ast.Continuation = null;
            for (@constCast(loop.continuations)) |*c| {
                if (std.mem.eql(u8, c.branch, "done")) done_cont = c;
            }
            if (done_cont == null) {
                const new_done = ast.Continuation{
                    .branch = try self.allocator.dupe(u8, "done"),
                    .binding = null,
                    .condition = null,
                    .node = null,
                    .indent = for_cont.indent,
                    .continuations = &.{},
                };
                const grown = try self.allocator.alloc(ast.Continuation, loop.continuations.len + 1);
                @memcpy(grown[0..loop.continuations.len], loop.continuations);
                grown[loop.continuations.len] = new_done;
                loop.continuations = grown;
                done_cont = &grown[grown.len - 1];
            }
            const d = done_cont.?;
            // prepend discharge chain: d.node = post[0], then chain rest
            var dtail = try self.allocator.create(ast.Continuation);
            dtail.* = .{ .branch = "", .binding = null, .condition = null, .node = d.node, .indent = d.indent, .continuations = d.continuations };
            var j = post.items.len;
            while (j > 1) {
                j -= 1;
                const prev = dtail;
                dtail = try self.allocator.create(ast.Continuation);
                dtail.* = .{ .branch = "", .binding = null, .condition = null, .node = post.items[j].*, .indent = d.indent, .continuations = try self.allocator.alloc(ast.Continuation, 1) };
                @constCast(dtail.continuations)[0] = prev.*;
                self.allocator.destroy(prev);
            }
            const dchain = try self.allocator.alloc(ast.Continuation, 1);
            dchain[0] = dtail.*;
            self.allocator.destroy(dtail);
            d.node = post.items[0].*;
            d.continuations = dchain;
        }
    }

    // Peel the first *taken* iteration. Its owned tree never escapes: the
    // original producer, read and discharge stay together, behind the guard.
    // A private tail worker repeats only the scalar transition. In particular
    // an empty invocation still does no allocation and no checked arithmetic.
    const Tail = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }

        fn call(c: *const ast.Continuation) ?*const ast.Invocation {
            if (c.condition != null or c.post_condition != null or c.binding != null or
                c.kind != .terminal or c.destructure.len != 0 or c.produce.len != 0) return null;
            if (c.node == null or c.node.? != .invocation) return null;
            const i = &c.node.?.invocation;
            if (i.path.segments.len != 1 or i.annotations.len != 0 or i.variant != null or
                i.inline_body != null or i.preamble_code != null or i.inserted_by_tap or
                i.return_binding_annotations.len != 0 or i.return_destructure.len != 0) return null;
            return i;
        }

        fn next(c: *const ast.Continuation) ?*const ast.Continuation {
            if (c.continuations.len != 1 or c.continuations[0].branch.len != 0) return null;
            return &c.continuations[0];
        }

        fn integer(t: []const u8) bool {
            return eq(t, "i64") or eq(t, "u64") or eq(t, "usize") or eq(t, "i32") or eq(t, "u32");
        }

        fn decimal(s: []const u8) bool {
            return s.len != 0 and std.mem.indexOfNone(u8, s, "0123456789") == null;
        }

        // Only allow expressions over lexical inputs and earlier results.
        // A borrow may be unwrapped to read a field; calls, address casts,
        // globals, subscripts and host expressions fall outside this proof.
        const Scope = struct {
            fields: []const ast.Field,
            parent: ?*const Scope = null,
            binding: ?[]const u8 = null,

            fn contains(self: Scope, word: []const u8) bool {
                if (self.binding) |b| if (eq(word, b)) return true;
                if (self.parent) |p| return p.contains(word);
                for (self.fields) |field| if (eq(field.name, word)) return true;
                return false;
            }

            fn expression(self: Scope, s: []const u8) bool {
                var it = std.mem.tokenizeAny(u8, s, " +-*/%<>=!\t\n\r");
                while (it.next()) |word| {
                    if (decimal(word) or eq(word, "null") or self.contains(word)) continue;
                    const dot = std.mem.indexOf(u8, word, ".?.") orelse return false;
                    if (!self.contains(word[0..dot]) or !isPlainIdentifier(word[dot + 3 ..])) return false;
                }
                return s.len != 0;
            }
        };

        fn local(pass: *InvariantHoist, path: ast.DottedPath, name: []const u8) bool {
            return path.segments.len == 1 and pass.sameModule(path) and eq(lastSeg(path), name);
        }

        fn control(i: *const ast.Invocation) bool {
            const q = i.path.module_qualifier orelse return false;
            return (eq(q, "std.control") or eq(q, "std/control")) and eq(lastSeg(i.path), "if") and i.args.len == 1;
        }

        // A fresh obligation alone says nothing about side effects. Only
        // accept producers ending in a real mint, and readers with no calls
        // except their own recursion and control.
        fn closed(pass: *InvariantHoist, c: *const ast.Continuation, name: []const u8, producer: bool, scope: Scope) bool {
            if (c.condition != null or c.post_condition != null or c.binding != null or c.kind != .terminal) return false;
            const n = c.node orelse return false;
            switch (n) {
                .invocation => {},
                .branch_constructor => |b| return !producer and b.is_bare_return and c.continuations.len == 0 and
                    scope.expression(b.plain_value orelse return false),
                .expression => |e| return !producer and c.continuations.len == 0 and scope.expression(e),
                else => return false,
            }
            const i = call(c) orelse return false;
            if (producer and isTreeLaneVerb(i.path, "mint")) {
                if (i.args.len != 2 or !isPlainIdentifier(i.args[0].value)) return false;
                var fields = std.mem.tokenizeScalar(u8, i.args[1].value, ',');
                while (fields.next()) |field| {
                    const start = if (std.mem.indexOfScalar(u8, field, ':')) |j| j + 1 else 0;
                    if (!scope.expression(field[start..])) return false;
                }
                const end = next(c) orelse return false;
                if (end.node == null or end.node.? != .branch_constructor or end.continuations.len != 0 or end.condition != null) return false;
                const ret = end.node.?.branch_constructor;
                return ret.is_bare_return and eq(ret.plain_value orelse return false, i.return_binding orelse return false);
            }
            if (!control(i) and !local(pass, i.path, name)) return false;
            for (i.args) |a| if (!scope.expression(a.value)) return false;
            const child_scope = Scope{ .fields = &.{}, .parent = &scope, .binding = i.return_binding };
            for (c.continuations) |*child| if (!closed(pass, child, name, producer, child_scope)) return false;
            return c.continuations.len != 0;
        }

        fn lookup(pass: *InvariantHoist, items: []const ast.Item, name: []const u8) ?struct { decl: *const ast.EventDecl, flow: *const ast.Flow } {
            var decl: ?*const ast.EventDecl = null;
            var flow: ?*const ast.Flow = null;
            for (items) |*item| switch (item.*) {
                .event_decl => |*e| if (local(pass, e.path, name)) {
                    if (decl != null or e.annotations.len != 0 or e.branches.len != 0) return null;
                    decl = e;
                },
                .flow => |*f| if (f.impl_of != null and local(pass, f.impl_of.?, name)) {
                    if (flow != null or f.annotations.len != 0 or f.impl_variant != null or f.pre_label != null or
                        f.inline_body != null or f.preamble_code != null) return null;
                    flow = f;
                },
                .proc_decl => |*p| if (local(pass, p.path, name)) return null,
                .event_tap => return null,
                else => {},
            };
            return .{ .decl = decl orelse return null, .flow = flow orelse return null };
        }
    };

    fn liftTail(self: *InvariantHoist, items: []const ast.Item, f: *const ast.Flow, extra: *std.ArrayList(ast.Item)) !void {
        const path = f.impl_of orelse return;
        const guard = Tail.call(&f.body) orelse return;
        if (!Tail.control(guard) or f.body.continuations.len != 2) return;
        const arms = f.body.continuations;
        const run: usize = if (arms[0].node != null and arms[0].node.? == .expression) 1 else 0;
        const exit = arms[1 - run];
        if (exit.binding != null or exit.post_condition != null or exit.kind != .terminal or
            exit.node == null or exit.node.? != .expression or exit.continuations.len != 0 or exit.condition != null or
            !Tail.eq(arms[run].branch, if (run == 1) "else" else "then") or
            !Tail.eq(exit.branch, if (run == 1) "then" else "else")) return;
        const build = Tail.call(&arms[run]) orelse return;
        const inspect_step = Tail.next(&arms[run]) orelse return;
        const inspect = Tail.call(inspect_step) orelse return;
        const drop_step = Tail.next(inspect_step) orelse return;
        const drop = Tail.call(drop_step) orelse return;
        if (!isTreeLaneVerb(drop.path, "dispose")) return;
        const step = Tail.next(drop_step) orelse return;
        const recur = Tail.call(step) orelse return;
        const name = lastSeg(path);
        if (!Tail.local(self, recur.path, name)) return;
        const result = Tail.next(step) orelse return;
        if (result.binding != null or result.post_condition != null or result.kind != .terminal or
            result.node == null or result.node.? != .branch_constructor or result.continuations.len != 0 or result.condition != null) return;
        const ret = result.node.?.branch_constructor;
        if (!ret.is_bare_return or !Tail.eq(ret.plain_value orelse return, recur.return_binding orelse return)) return;
        const root = build.return_binding orelse return;
        const value = inspect.return_binding orelse return;
        if (!isPlainIdentifier(root) or Tail.eq(root, "_") or !isPlainIdentifier(value) or Tail.eq(value, "_") or Tail.eq(root, value) or
            !Tail.eq(drop.return_binding orelse return, "_") or drop.args.len != 1 or !Tail.eq(drop.args[0].value, root) or
            inspect.args.len != 1 or !Tail.eq(inspect.args[0].value, root)) return;

        const driver = Tail.lookup(self, items, name) orelse return;
        const fields = driver.decl.input.fields;
        const inputs_scope = Tail.Scope{ .fields = fields };
        const update_scope = Tail.Scope{ .fields = fields, .binding = value };
        if (driver.flow != f or f.super_shape != null or driver.decl.return_phantom != null or !Tail.integer(driver.decl.return_type orelse return) or
            !inputs_scope.expression(guard.args[0].value) or !inputs_scope.expression(exit.node.?.expression) or recur.args.len != fields.len) return;
        for (fields) |field| {
            if (field.phantom != null or field.default != null or field.type_annotations.len != 0 or !Tail.integer(field.type) or Tail.eq(field.name, value) or Tail.eq(field.name, root)) return;
            const a = findArgByParam(recur.args, field.name) orelse return;
            if (!update_scope.expression(a.value)) return;
        }
        var used = false;
        for (recur.args) |a| {
            if (textMentionsName(a.value, value)) used = true;
        }
        if (!used) return;
        if (!self.sameModule(build.path) or !self.sameModule(inspect.path)) return;
        for (build.args) |a| if (!Tail.decimal(a.value)) return;
        const maker = Tail.lookup(self, items, lastSeg(build.path)) orelse return;
        const reader = Tail.lookup(self, items, lastSeg(inspect.path)) orelse return;
        if (!Tail.eq(maker.decl.return_phantom orelse "", "owned!") or maker.decl.input.fields.len != build.args.len or
            reader.decl.input.fields.len != 1 or reader.decl.return_phantom != null) return;
        const tree_type = maker.decl.return_type orelse return;
        const borrow = reader.decl.input.fields[0];
        if (!std.mem.startsWith(u8, tree_type, "*") or !Tail.eq(borrow.phantom orelse "", "*") or
            !Tail.eq(std.mem.trimStart(u8, borrow.type, "?"), tree_type)) return;
        const scalar_type = reader.decl.return_type orelse return;
        if (!Tail.integer(scalar_type)) return;
        for (maker.decl.input.fields) |field| if (!Tail.integer(field.type) or field.phantom != null) return;
        if (!Tail.closed(self, &maker.flow.body, lastSeg(build.path), true, .{ .fields = maker.decl.input.fields }) or
            !Tail.closed(self, &reader.flow.body, lastSeg(inspect.path), false, .{ .fields = reader.decl.input.fields })) return;

        const alloc = self.allocator;
        const worker = try std.fmt.allocPrint(alloc, "__koru_invariant_{s}", .{name});
        if (self.events.contains(worker) or self.impls.contains(worker)) return;
        const target: ast.DottedPath = .{ .module_qualifier = path.module_qualifier, .segments = &.{worker} };
        var decl = driver.decl.*;
        decl.path = try clonePath(alloc, target);
        decl.is_public = false;
        decl.module = try alloc.dupe(u8, decl.module);
        decl.prose = "";
        decl.return_type = try alloc.dupe(u8, decl.return_type.?);
        const inputs = try alloc.alloc(ast.Field, fields.len + 1);
        @memcpy(inputs[0..fields.len], fields);
        inputs[fields.len] = .{ .name = value, .type = scalar_type };
        decl.input.fields = try cloneFields(alloc, inputs);

        var jump = recur.*;
        jump.path = try clonePath(alloc, target);
        const args = try alloc.alloc(ast.Arg, recur.args.len + 1);
        @memcpy(args[0..recur.args.len], recur.args);
        args[recur.args.len] = .{ .name = try alloc.dupe(u8, value), .value = try alloc.dupe(u8, value), .had_explicit_label = true };
        jump.args = args;
        var loop = f.*;
        loop.impl_of = try clonePath(alloc, target);
        loop.module = try alloc.dupe(u8, f.module);
        var branches = [2]ast.Continuation{ arms[0], arms[1] };
        branches[run].node = .{ .invocation = jump };
        branches[run].continuations = step.continuations;
        branches[1 - run].node = .{ .expression = try alloc.dupe(u8, exit.node.?.expression) };
        loop.body.node = .{ .invocation = try cloneInvocation(alloc, guard.*) };
        loop.body.continuations = try cloneContinuations(alloc, &branches);
        // cloneArg shares optional syntax pointers. Only the original site
        // owns those. These scalar calls can be lowered from their text.
        for ([_]*const ast.Invocation{loop.inv(), &loop.body.continuations[run].node.?.invocation}) |inv| {
            for (@constCast(inv.args)) |*arg| {
                arg.parsed_expression = null;
                arg.expression_value = null;
                arg.source_value = null;
            }
        }
        try extra.append(alloc, .{ .event_decl = decl });
        try extra.append(alloc, .{ .flow = loop });
        @constCast(step).node = .{ .invocation = jump };
    }

    fn visitItems(self: *InvariantHoist, items: []const ast.Item) !void {
        for (items) |*item| {
            switch (item.*) {
                .flow => |*flow| try self.visitCont(@constCast(&flow.body)),
                .module_decl => |*m| try self.visitItems(m.items),
                else => {},
            }
        }
    }
};

/// A qualified call (`mod:x(...)`) whose tor decl never made it into the
/// program is unresolvable — almost always a missing `import`. Refuse with
/// teaching instead of emitting a name-mangled handler whose args were never
/// bound (the record-arg garble: an import-less `std/io:print.ln` compiled to
/// `.@"{{ … }}" = "{{ … }}"` and died as a Zig error, found 2026-10-26 while
/// pinning the invariant hoist).
fn collectModuleNames(allocator: std.mem.Allocator, items: []const ast.Item, modules: *std.StringHashMap(void)) !void {
    for (items) |*item| {
        switch (item.*) {
            .module_decl => |*m| {
                try modules.put(m.logical_name, {});
                try collectModuleNames(allocator, m.items, modules);
            },
            .event_decl => |*ev| if (ev.path.module_qualifier) |q| {
                try modules.put(q, {});
            },
            .proc_decl => |*pr| if (pr.path.module_qualifier) |q| {
                try modules.put(q, {});
            },
            else => {},
        }
    }
}

fn checkContCalls(cont: *const ast.Continuation, modules: *const std.StringHashMap(void), home_module: []const u8, allocator: std.mem.Allocator, reporter: *errors_mod.ErrorReporter) !void {
    if (cont.node) |n| {
        const inv: ?ast.Invocation = switch (n) {
            .invocation => |iv| iv,
            .label_with_invocation => |li| li.invocation,
            else => null,
        };
        if (inv) |iv| {
            if (iv.path.module_qualifier) |q| {
                // Self-qualified calls (canonicalize stamps the enclosing
                // module on bare names before ambient builtins resolve) and
                // tap-inserted steps are exempt — everything else must name
                // a module whose decls are in the program.
                const self = std.mem.eql(u8, q, home_module);
                if (!self and !iv.inserted_by_tap and !iv.from_opaque_tap and !modules.contains(q)) {
                    const import_path = try allocator.dupe(u8, q);
                    for (import_path) |*c| {
                        if (c.* == '.') c.* = '/';
                    }
                    var dotted = std.ArrayList(u8).initCapacity(allocator, 32) catch return;
                    defer dotted.deinit(allocator);
                    for (iv.path.segments, 0..) |seg, si| {
                        if (si > 0) try dotted.append(allocator, '.');
                        try dotted.appendSlice(allocator, seg);
                    }
                    try reporter.addErrorAtLocationWithHint(
                        .KORU040,
                        cont.location,
                        "call to `{s}:{s}` cannot be resolved — module `{s}` declares nothing in this program",
                        .{ q, dotted.items, q },
                        "if `{s}` is a module, it needs `import {s}` at file scope (`~import {s}` in a .kz)",
                        .{ q, import_path, import_path },
                    );
                }
            }
        }
    }
    for (@constCast(cont.continuations)) |*c| try checkContCalls(c, modules, home_module, allocator, reporter);
}

fn checkItemCalls(items: []const ast.Item, modules: *const std.StringHashMap(void), allocator: std.mem.Allocator, reporter: *errors_mod.ErrorReporter, home_module: []const u8) !void {
    for (items) |*item| {
        switch (item.*) {
            .flow => |*flow| try checkContCalls(&flow.body, modules, home_module, allocator, reporter),
            .module_decl => |*m| try checkItemCalls(m.items, modules, allocator, reporter, m.logical_name),
            .event_tap => |*tap| {
                for (@constCast(tap.continuations)) |*c| try checkContCalls(c, modules, home_module, allocator, reporter);
            },
            else => {},
        }
    }
}

pub fn refuseUnresolvableQualifiedCalls(
    allocator: std.mem.Allocator,
    source_file: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    var modules = std.StringHashMap(void).init(allocator);
    defer modules.deinit();
    try collectModuleNames(allocator, source_file.items, &modules);
    try checkItemCalls(source_file.items, &modules, allocator, reporter, source_file.main_module_name);
}

/// Loop-invariant prefix hoist — see InvariantHoist's doc comment for the
/// ruling. Runs after purity marking, before emission.
pub fn hoistInvariantLoopPrefix(
    allocator: std.mem.Allocator,
    source_file: *ast.Program,
    reporter: *errors_mod.ErrorReporter,
) !void {
    _ = reporter;
    var pass = InvariantHoist.init(allocator, source_file.main_module_name);
    defer {
        pass.events.deinit();
        pass.impls.deinit();
        pass.memo.deinit();
    }
    try pass.buildMaps(source_file.items);
    try pass.visitItems(source_file.items);
    var extra: std.ArrayList(ast.Item) = .empty;
    defer extra.deinit(allocator);
    for (source_file.items) |*item| {
        if (item.* == .flow) try pass.liftTail(source_file.items, &item.flow, &extra);
    }
    if (extra.items.len != 0) {
        source_file.items = try std.mem.concat(allocator, ast.Item, &.{ source_file.items, extra.items });
    }
}

// Bounded scalar recursive unrolling — coverage cell for challenge 035
// (peeling). See replay-035-scalar-unrolling.md for the predicate, the
// proof it carries, and the coverage map. Lives here (not a new Zig
// module) because the git-wall pins koru_std/compiler.kz line count.
pub const RecursionUnroll = struct {
    const INT_TYPES = [_][]const u8{
        "i8",  "i16",  "i32",  "i64",  "i128", "isize",
        "u8",  "u16",  "u32",  "u64",  "u128", "usize",
    };
    
    fn isIntType(t: []const u8) bool {
        for (INT_TYPES) |k| {
            if (std.mem.eql(u8, t, k)) return true;
        }
        return false;
    }
    
    fn pathsEqual(a: *const ast.DottedPath, b: *const ast.DottedPath) bool {
        const aq = a.module_qualifier orelse "";
        const bq = b.module_qualifier orelse "";
        if (!std.mem.eql(u8, aq, bq)) return false;
        if (a.segments.len != b.segments.len) return false;
        for (a.segments, b.segments) |x, y| {
            if (!std.mem.eql(u8, x, y)) return false;
        }
        return true;
    }
    
    fn lastSegment(p: *const ast.DottedPath) []const u8 {
        return p.segments[p.segments.len - 1];
    }
    
    fn isIfKeyword(p: *const ast.DottedPath) bool {
        // Canonical `std.control:if` (emitter_helpers.zig:9645 predicate); the
        // unqualified spelling is accepted for pre-resolution shapes.
        const mq = p.module_qualifier orelse "";
        const qualified = std.mem.eql(u8, mq, "std.control");
        const bare = mq.len == 0;
        if (!qualified and !bare) return false;
        return p.segments.len == 1 and std.mem.eql(u8, p.segments[0], "if");
    }
    
    /// Scalar arithmetic/logic text only — anything that could hide a call,
    /// builtin, string, index or statement boundary refuses.
    fn exprOk(text: []const u8) bool {
        if (text.len == 0) return false;
        for (text) |c| {
            switch (c) {
                '@', '"', '\'', '[', ']', '{', '}', ';', '`', '?', '\\', '\n', '\r' => return false,
                else => {},
            }
        }
        return true;
    }
    
    /// `param - <positive int>` (any spacing) — the constant-decrement witness.
    fn matchesDecrement(argval: []const u8, param: []const u8) bool {
        var s = std.mem.trim(u8, argval, " \t");
        if (!std.mem.startsWith(u8, s, param)) return false;
        s = s[param.len..];
        s = std.mem.trimLeft(u8, s, " \t");
        if (s.len == 0 or s[0] != '-') return false;
        s = s[1..];
        s = std.mem.trimLeft(u8, s, " \t");
        if (s.len == 0) return false;
        for (s) |c| {
            if (c < '0' or c > '9') return false;
        }
        return true;
    }
    
    fn identChar(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_';
    }
    
    /// Identifier-boundary mention check — does `text` reference `name`?
    fn textMentions(text: []const u8, name: []const u8) bool {
        var i: usize = 0;
        while (i + name.len <= text.len) : (i += 1) {
            if (std.mem.startsWith(u8, text[i..], name)) {
                const j = i + name.len;
                const left_ok = i == 0 or !identChar(text[i - 1]);
                const right_ok = j >= text.len or !identChar(text[j]);
                if (left_ok and right_ok) return true;
            }
        }
        return false;
    }
    
    /// All right-hand sides belong to the caller. Scan only the original
    /// expression so a swap (x -> y, y -> x) cannot rewrite its own output.
    fn substituteAll(al: std.mem.Allocator, text: []const u8, env: *const std.StringHashMap([]const u8)) ![]u8 {
        if (env.count() == 0) return al.dupe(u8, text);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(al);
        var start: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            if (!identChar(text[i])) {
                i += 1;
                continue;
            }
            const name_start = i;
            while (i < text.len and identChar(text[i])) i += 1;
            const replacement = env.get(text[name_start..i]) orelse continue;
            try out.appendSlice(al, text[start..name_start]);
            try out.append(al, '(');
            try out.appendSlice(al, replacement);
            try out.append(al, ')');
            start = i;
        }
        try out.appendSlice(al, text[start..]);
        return out.toOwnedSlice(al);
    }

    fn findArg(args: []const ast.Arg, name: []const u8) ?[]const u8 {
        for (args) |a| {
            if (std.mem.eql(u8, a.name, name)) return a.value;
        }
        return null;
    }
    
    const Stat = struct { total: usize = 0, dec: usize = 0 };
    const Stats = std.AutoHashMap(usize, Stat);
    
    pub const Unroll = struct {
        allocator: std.mem.Allocator,
        max_depth: u32 = 2,
        transformed: usize = 0,
        debug: bool = false,
    
        const HardDepthCap: u32 = 3;
        const MaxBodyCopies: usize = 64;
    
        pub fn run(program: *const ast.Program, allocator: std.mem.Allocator) usize {
            var u = Unroll{ .allocator = allocator };
            u.debug = std.posix.getenv("KORU_UNROLL_DEBUG") != null;
            if (std.posix.getenv("KORU_UNROLL_OFF") != null) return 0;
            runItems(@constCast(program.items), program.main_module_name, &u);
            return u.transformed;
        }
    
        /// Recurse module_decl nesting — dead_strip/tap_transformer walk the
        /// same way; top-level-only iteration would miss module-scoped impls.
        fn runItems(items: []ast.Item, main_module_name: []const u8, u: *Unroll) void {
            for (items) |*item| {
                switch (item.*) {
                    .flow => |*f| u.tryFlow(f, items, main_module_name),
                    .module_decl => |*m| runItems(@constCast(m.items), main_module_name, u),
                    else => {},
                }
            }
        }
    
        fn log(self: *Unroll, comptime fmt: []const u8, args: anytype) void {
            if (self.debug) std.debug.print(fmt, args);
        }
    
        fn bodyCopies(s: usize, d: u32) usize {
            var num: usize = 1;
            var i: u32 = 0;
            while (i <= d) : (i += 1) num *= s;
            return (num - 1) / (s - 1);
        }
    
        fn tryFlow(self: *Unroll, flow: *ast.Flow, items: []ast.Item, main_module_name: []const u8) void {
            const impl_of = flow.impl_of orelse return;
            if (flow.inline_body != null or flow.preamble_code != null or
                flow.pre_label != null or flow.impl_variant != null) return;
    
            var event: ?*const ast.EventDecl = null;
            for (items) |*item| {
                switch (item.*) {
                    .event_decl => |*e| {
                        if (pathsEqual(&e.path, &impl_of)) {
                            event = e;
                            break;
                        }
                    },
                    else => {},
                }
            }
            const ev = event orelse {
                self.log("unroll: {s}: no tor decl\n", .{lastSegment(&impl_of)});
                return;
            };
    
            if (self.debug) {
                std.debug.print("unroll-dbg {s}: rt={?s} branches={d} fields={d} mq={?s} segs={d}\n", .{
                    lastSegment(&ev.path),
                    ev.return_type,
                    ev.branches.len,
                    ev.input.fields.len,
                    ev.path.module_qualifier,
                    ev.path.segments.len,
                });
                for (ev.input.fields) |f| {
                    std.debug.print("  field {s}: {s} src={any} expr={any}\n", .{ f.name, f.type, f.is_source, f.is_expression });
                }
            }
            if (!eventEligible(ev, main_module_name)) {
                self.log("unroll: {s}: tor ineligible\n", .{lastSegment(&ev.path)});
                return;
            }
    
            const param_names = self.allocator.alloc([]const u8, ev.input.fields.len) catch return;
            defer self.allocator.free(param_names);
            for (ev.input.fields, 0..) |f, i| param_names[i] = f.name;
    
            var stats = Stats.init(self.allocator);
            defer stats.deinit();
            for (0..param_names.len) |i| {
                stats.put(i, .{}) catch return;
            }
            var binds = std.StringHashMap(void).init(self.allocator);
            defer binds.deinit();
    
            if (!checkCont(&flow.body, ev, &impl_of, &stats, param_names, &binds, self)) {
                self.log("unroll: {s}: body shape refused\n", .{lastSegment(&ev.path)});
                return;
            }
    
            // Designated decreasing param: total>0 and dec==total on every site.
            var designated: ?usize = null;
            var sit = stats.iterator();
            while (sit.next()) |kv| {
                if (kv.value_ptr.total > 0 and kv.value_ptr.dec == kv.value_ptr.total) {
                    designated = kv.key_ptr.*;
                    break;
                }
            }
            if (designated == null) {
                self.log("unroll: {s}: no decreasing param\n", .{lastSegment(&ev.path)});
                return;
            }
    
            const s = blk: {
                var it2 = stats.iterator();
                var m: usize = 0;
                while (it2.next()) |kv| m = @max(m, kv.value_ptr.total);
                break :blk m;
            };
            // s<=1 refuses: s=0 has no self-call (nothing to peel) and
            // s=1 is linear recursion — bodyCopies divides by (s-1), and
            // v1's eligible set is the s>=2 kernels anyway.
            if (s <= 1) return;
    
            var depth: u32 = 0;
            var d: u32 = 1;
            while (d <= self.max_depth and d <= HardDepthCap) : (d += 1) {
                if (bodyCopies(s, d) <= MaxBodyCopies) depth = d;
            }
            if (depth == 0) {
                self.log("unroll: {s}: growth cap refuses (s={d})\n", .{ lastSegment(&ev.path), s });
                return;
            }
    
            const call_name = std.fmt.allocPrint(self.allocator, "main_module.{s}_event", .{lastSegment(&impl_of)}) catch return;
            defer self.allocator.free(call_name);
    
            const bind_names = self.allocator.alloc([]const u8, binds.count()) catch return;
            defer self.allocator.free(bind_names);
            {
                var bi = binds.keyIterator();
                var n: usize = 0;
                while (bi.next()) |k| : (n += 1) bind_names[n] = k.*;
            }
    
            var buf: std.ArrayList(u8) = .{};
            defer buf.deinit(self.allocator);
            var gen = Gen{
                .al = self.allocator,
                .buf = &buf,
                .params = param_names,
                .call_name = call_name,
                .impl_body = &flow.body,
                .bind_names = bind_names,
                .max_depth = depth,
                .ctr = 0,
            };
            // Top-level env stays EMPTY: param→param identity mappings
            // would parenthesize bare identifiers ((n) - 1) and break the
            // substituted-guard fingerprint the pins assert ((n - 1) < 2).
            var env = std.StringHashMap([]const u8).init(self.allocator);
            defer env.deinit();
            gen.emitCont(&flow.body, &env, 0, .ret);
            // The generated machine IS the whole body: mark it a statement
            // body (//@koru:inline_stmt) so emitInlineBodyNode emits it
            // verbatim — the original branched continuations are the
            // un-unrolled arms and must NOT re-emit (they stay in the AST
            // for the frontend's branch checks; emission skips them on the
            // statement path).
            flow.inline_body = std.fmt.allocPrint(self.allocator, "//@koru:inline_stmt\n{s}", .{buf.items}) catch return;
            self.transformed += 1;
            self.log("unroll: {s}: transformed depth={d} s={d}\n", .{ lastSegment(&ev.path), depth, s });
        }
    };
    
    fn eventEligible(ev: *const ast.EventDecl, main_module_name: []const u8) bool {
        const rt = ev.return_type orelse return false;
        if (!isIntType(rt)) return false;
        if (ev.return_phantom != null) return false;
        if (ev.branches.len != 0) return false;
        if (ev.input.fields.len == 0) return false;
        for (ev.input.fields) |f| {
            if (!isIntType(f.type)) return false;
            if (f.is_source or f.is_expression) return false;
        }
        // Entry-module tors only: they emit as `main_module.<seg>_event`,
        // which is the residual-call spelling the generator hardcodes. An
        // imported module's tor would emit under its own module struct —
        // refuse rather than guess the name.
        const q = ev.path.module_qualifier orelse main_module_name;
        if (!std.mem.eql(u8, q, main_module_name)) return false;
        return ev.path.segments.len == 1;
    }
    
    fn checkCont(
        cont: *const ast.Continuation,
        ev: *const ast.EventDecl,
        evpath: *const ast.DottedPath,
        stats: *Stats,
        param_names: []const []const u8,
        binds: *std.StringHashMap(void),
        self: *Unroll,
    ) bool {
        if (cont.condition != null or cont.post_condition != null or
            cont.binding != null or cont.produce.len != 0 or
            cont.destructure.len != 0 or cont.destructure_named or
            cont.is_catchall or cont.kind != .terminal)
        {
            if (self.debug) std.debug.print("unroll-rej cont-fields branch={s} cond={any} bind={any} prod={d} kind={s}\n", .{ cont.branch, cont.condition != null, cont.binding != null, cont.produce.len, @tagName(cont.kind) });
            return false;
        }
        const node = cont.node orelse {
            if (self.debug and cont.continuations.len != 0) std.debug.print("unroll-rej null-node-with-conts branch={s}\n", .{cont.branch});
            return cont.continuations.len == 0;
        };
        switch (node) {
            .invocation => |inv| {
                if (inv.inline_body != null or inv.preamble_code != null or
                    inv.return_destructure.len != 0 or inv.variant != null or
                    inv.return_binding_annotations.len != 0)
                {
                    if (self.debug) std.debug.print("unroll-rej inv-marks path={s}\n", .{lastSegment(&inv.path)});
                    return false;
                }
                if (pathsEqual(&inv.path, evpath)) {
                    const rb = inv.return_binding orelse {
                        if (self.debug) std.debug.print("unroll-rej selfcall-norb\n", .{});
                        return false;
                    };
                    if (rb.len == 0 or std.mem.eql(u8, rb, "_")) return false;
                    if (inv.args.len != param_names.len) {
                        if (self.debug) std.debug.print("unroll-rej selfcall-arity {d}!={d}\n", .{ inv.args.len, param_names.len });
                        return false;
                    }
                    var names = std.StringHashMap(void).init(self.allocator);
                    defer names.deinit();
                    for (inv.args) |a| {
                        if (!exprOk(a.value)) {
                            if (self.debug) std.debug.print("unroll-rej badexpr '{s}'\n", .{a.value});
                            return false;
                        }
                        if (names.contains(a.name)) return false;
                        names.put(a.name, {}) catch return false;
                    }
                    binds.put(rb, {}) catch return false;
                    for (param_names, 0..) |pn, i| {
                        const av = findArg(inv.args, pn) orelse return false;
                        const gop = stats.getPtr(i).?;
                        gop.total += 1;
                        if (matchesDecrement(av, pn)) gop.dec += 1;
                    }
                } else if (isIfKeyword(&inv.path)) {
                    if (inv.args.len != 1 or !exprOk(inv.args[0].value)) {
                        if (self.debug) std.debug.print("unroll-rej if-args {d}\n", .{inv.args.len});
                        return false;
                    }
                } else {
                    if (self.debug) std.debug.print("unroll-rej foreign-inv {s}\n", .{lastSegment(&inv.path)});
                    return false;
                }
            },
            .expression => |t| {
                if (!exprOk(t)) {
                    if (self.debug) std.debug.print("unroll-rej badleaf '{s}'\n", .{t});
                    return false;
                }
                if (cont.continuations.len != 0) return false;
            },
            .branch_constructor => |bc| {
                if (!bc.is_bare_return or bc.plain_value == null or
                    bc.fields.len != 0 or !exprOk(bc.plain_value.?))
                {
                    if (self.debug) std.debug.print("unroll-rej bc bare={any} pv={?s}\n", .{ bc.is_bare_return, bc.plain_value });
                    return false;
                }
                if (cont.continuations.len != 0) return false;
            },
            else => {
                if (self.debug) std.debug.print("unroll-rej nodetype {s}\n", .{@tagName(node)});
                return false;
            },
        }
        for (cont.continuations) |*cc| {
            if (!checkCont(cc, ev, evpath, stats, param_names, binds, self)) return false;
        }
        return true;
    }
    
    const Gen = struct {
        al: std.mem.Allocator,
        buf: *std.ArrayList(u8),
        params: []const []const u8,
        call_name: []const u8,
        impl_body: *const ast.Continuation,
        bind_names: []const []const u8,
        max_depth: u32,
        ctr: usize,
    
        const Mode = union(enum) { ret, brk: []const u8 };
    
        fn w(self: *Gen, comptime fmt: []const u8, args: anytype) void {
            const s = std.fmt.allocPrint(self.al, fmt, args) catch unreachable;
            self.buf.appendSlice(self.al, s) catch unreachable;
            self.al.free(s);
        }
    
        fn emitCont(self: *Gen, cont: *const ast.Continuation, env: *std.StringHashMap([]const u8), depth: u32, mode: Mode) void {
            const node = cont.node orelse return;
            switch (node) {
                .invocation => |inv| {
                    if (isIfKeyword(&inv.path)) {
                        self.emitIf(&inv, cont, env, depth, mode);
                        return;
                    }
                    self.emitCallBind(&inv, env, depth, mode);
                    self.emitSeq(cont.continuations, env, depth, mode);
                },
                .expression => |t| self.emitProduce(t, env, mode),
                .branch_constructor => |bc| self.emitProduce(bc.plain_value.?, env, mode),
                else => unreachable,
            }
        }
    
        fn emitSeq(self: *Gen, conts: []const ast.Continuation, env: *std.StringHashMap([]const u8), depth: u32, mode: Mode) void {
            for (conts) |*cc| self.emitCont(cc, env, depth, mode);
        }
    
        /// `const <rb_zig> = <value>;` — unrolled labeled block under the depth
        /// budget, residual `main_module.<ev>_event.handler(.{...})` at it.
        /// `rb_zig` resolves through env: top-level binds keep their source
        /// names, cloned bodies get fresh `__uN_*` names (Zig forbids shadowing,
        /// so every nesting level alpha-renames the body's bind set).
        fn emitCallBind(self: *Gen, inv: *const ast.Invocation, env: *std.StringHashMap([]const u8), depth: u32, mode: Mode) void {
            _ = mode;
            const rb = inv.return_binding.?;
            const rb_zig = env.get(rb) orelse rb;
            if (depth < self.max_depth) {
                self.ctr += 1;
                const label = std.fmt.allocPrint(self.al, "__koru_unroll_{d}", .{self.ctr}) catch unreachable;
                // env': params bound to substituted arg exprs; every body bind
                // alpha-renamed to a fresh name for this expansion level.
                var env2 = std.StringHashMap([]const u8).init(self.al);
                for (self.params) |pn| {
                    const av = findArg(inv.args, pn) orelse unreachable;
                    const sub = substituteAll(self.al, av, env) catch unreachable;
                    const wrapped = std.fmt.allocPrint(self.al, "({s})", .{sub}) catch unreachable;
                    env2.put(pn, wrapped) catch unreachable;
                }
                for (self.bind_names) |bn| {
                    const fresh = std.fmt.allocPrint(self.al, "__u{d}_{s}", .{ self.ctr, bn }) catch unreachable;
                    env2.put(bn, fresh) catch unreachable;
                }
                self.w("const {s} = {s}: {{\n", .{ rb_zig, label });
                self.emitCont(self.impl_body, &env2, depth + 1, .{ .brk = label });
                self.w("}};\n", .{});
            } else {
                self.w("const {s} = {s}.handler(&.{{", .{ rb_zig, self.call_name });
                for (self.params, 0..) |pn, i| {
                    if (i > 0) self.w(", ", .{});
                    const av = findArg(inv.args, pn).?;
                    const sub = substituteAll(self.al, av, env) catch unreachable;
                    self.w(".{s} = {s}", .{ pn, sub });
                }
                self.w("}});\n", .{});
            }
        }
    
        fn emitIf(self: *Gen, inv: *const ast.Invocation, cont: *const ast.Continuation, env: *std.StringHashMap([]const u8), depth: u32, mode: Mode) void {
            const cond = substituteAll(self.al, inv.args[0].value, env) catch unreachable;
            var then_c: ?*const ast.Continuation = null;
            var else_c: ?*const ast.Continuation = null;
            for (cont.continuations) |*cc| {
                if (std.mem.eql(u8, cc.branch, "then")) {
                    then_c = cc;
                } else {
                    else_c = cc;
                }
            }
            const tc = then_c orelse return;
            const ec = else_c orelse return;
            self.w("if ({s}) {{\n", .{cond});
            self.emitCont(tc, env, depth, mode);
            self.w("}} else {{\n", .{});
            self.emitCont(ec, env, depth, mode);
            self.w("}}\n", .{});
        }
    
        fn emitProduce(self: *Gen, raw: []const u8, env: *std.StringHashMap([]const u8), mode: Mode) void {
            const e = substituteAll(self.al, raw, env) catch unreachable;
            switch (mode) {
                .ret => self.w("return {s};\n", .{e}),
                .brk => |l| self.w("break :{s} {s};\n", .{ l, e }),
            }
        }
    };
};

test "recursive arguments are substituted simultaneously at identifier boundaries" {
    const allocator = std.testing.allocator;
    var env = std.StringHashMap([]const u8).init(allocator);
    defer env.deinit();
    try env.put("x", "y + 1");
    try env.put("y", "x");
    try env.put("a", "__u1_a");
    const result = try RecursionUnroll.substituteAll(allocator, "x * y + a + x1 + _x + 0xff", &env);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("(y + 1) * (x) + (__u1_a) + x1 + _x + 0xff", result);
}
