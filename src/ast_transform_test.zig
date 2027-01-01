const std = @import("std");
const ast = @import("ast");
const Parser = @import("parser").Parser;
const ast_transform = @import("ast_transform");
const errors = @import("errors");

// =============================================================================
// hoistInvariantLoopPrefix — the `for ! each` invariant-prefix pass.
// Positive: leading steps that never read the item lift out of the loop and
// the each-arm keeps only the item-dependent tail. Negative: a leading step
// that reads the item leaves the body untouched.
// =============================================================================

fn findFlowBodyIn(items: []const ast.Item) ?*ast.Continuation {
    for (items) |*item| {
        switch (item.*) {
            .flow => |*flow| if (flow.impl_of == null) return @constCast(&flow.body),
            .module_decl => |*m| if (findFlowBodyIn(m.items)) |c| return c,
            else => {},
        }
    }
    return null;
}

fn invName(cont: *const ast.Continuation) ?[]const u8 {
    const n = cont.node orelse return null;
    const inv = switch (n) {
        .invocation => |iv| iv,
        else => return null,
    };
    if (inv.path.segments.len == 0) return null;
    return inv.path.segments[inv.path.segments.len - 1];
}

fn findArm(cont: *ast.Continuation, branch: []const u8) ?*ast.Continuation {
    for (@constCast(cont.continuations)) |*c| {
        if (std.mem.eql(u8, c.branch, branch)) return c;
    }
    return null;
}

// `build`'s impl is a bare self-call: the cleanliness walk only needs a
// same-module flow impl whose transitive callees are clean — a `.visiting`
// recursion edge is skipped. No stdlib exists in a unit parse, so an `if`
// builtin would instead read as an unknown callee and taint the chain.
const PosSrc =
    \\~pub tor build { d: i64 } -> i64
    \\
    \\~build = build(d: d - 1): r -> r
    \\
    \\~capture { acc: 0[i64] }
    \\! as g |> for(0..10)
    \\    ! each _ |> build(d: 3): v |> captured { acc: g.acc + v }
    \\| captured res -> res
;

const NegSrc =
    \\~pub tor build { d: i64 } -> i64
    \\
    \\~build = build(d: d - 1): r -> r
    \\
    \\~capture { acc: 0[i64] }
    \\! as g |> for(1..5)
    \\    ! each i |> build(d: i): v |> captured { acc: g.acc + v }
    \\| captured res -> res
;

test "invariant leading step lifts out of the each body" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, PosSrc, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    const source_file = &parse_result.source_file;

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", PosSrc);
    defer reporter.deinit();

    // pre-hoist sanity: `as` arm holds the for, each holds build as step 0
    const body = findFlowBodyIn(source_file.items).?;
    const as_arm = findArm(body, "as").?;
    try std.testing.expectEqualStrings("for", invName(as_arm).?);

    try ast_transform.hoistInvariantLoopPrefix(arena_alloc, source_file, &reporter);

    // post-hoist: `as` arm now begins at `build`; the for rides an unnamed
    // continuation under it, and each keeps only the captured tail.
    try std.testing.expectEqualStrings("build", invName(as_arm).?);
    try std.testing.expect(as_arm.continuations.len == 1);
    const next = @constCast(&as_arm.continuations[0]);
    try std.testing.expectEqualStrings("", next.branch);
    try std.testing.expectEqualStrings("for", invName(next).?);
    const each_arm = findArm(next, "each").?;
    try std.testing.expectEqualStrings("captured", invName(each_arm).?);
}

test "item-bound leading step is not hoisted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, NegSrc, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    const source_file = &parse_result.source_file;

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", NegSrc);
    defer reporter.deinit();

    const body = findFlowBodyIn(source_file.items).?;
    const as_arm = findArm(body, "as").?;
    try std.testing.expectEqualStrings("for", invName(as_arm).?);

    try ast_transform.hoistInvariantLoopPrefix(arena_alloc, source_file, &reporter);

    // untouched: `as` still holds the for directly, each still starts at build
    try std.testing.expectEqualStrings("for", invName(as_arm).?);
    const each_arm = findArm(as_arm, "each").?;
    try std.testing.expectEqualStrings("build", invName(each_arm).?);
}

// A tor returning <owned!> is a mint — but only when its body is
// clean. A flow impl that returns <owned!> AND calls a denylisted
// effect must not classify clean: the hoist would collapse N loop
// calls into 1 and silently drop the effect (measured: a print inside
// such a producer ran once for a 4-iteration loop).
const EffectMintSrc =
    \\~pub tor make-io { d: i64 } -> *Node<owned!>
    \\
    \\~make-io = if(d > 0)
    \\    | then |> std/io:print.ln("x"): _ |> make-io(d: d - 1): n -> n
    \\    | else |> std/io:print.ln("x"): _ |> make-io(d: d - 1): n -> n
    \\
    \\~capture { acc: 0[i64] }
    \\! as g |> for(0..4)
    \\    ! each _ |> make-io(d: 0): t |> captured { acc: g.acc + 1 }
    \\| captured res -> res
;

test "owned-returning flow with denylisted call is not hoisted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, EffectMintSrc, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    const source_file = &parse_result.source_file;

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", EffectMintSrc);
    defer reporter.deinit();

    const body = findFlowBodyIn(source_file.items).?;
    const as_arm = findArm(body, "as").?;
    try ast_transform.hoistInvariantLoopPrefix(arena_alloc, source_file, &reporter);

    // untouched: the effectful producer stays inside the each body
    try std.testing.expectEqualStrings("for", invName(as_arm).?);
    const each_arm = findArm(as_arm, "each").?;
    try std.testing.expectEqualStrings("make-io", invName(each_arm).?);
}

// The other half of the contract: an <owned!>-returning flow whose body
// is clean (self-recursion only) is still a mint and still hoists — the
// check inspects the body, it does not ban flow impls.
const CleanMintSrc =
    \\~pub tor mint { d: i64 } -> *Node<owned!>
    \\
    \\~mint = mint(d: d - 1): r -> r
    \\
    \\~capture { acc: 0[i64] }
    \\! as g |> for(0..4)
    \\    ! each _ |> mint(d: 0): t |> captured { acc: g.acc + 1 }
    \\| captured res -> res
;

test "owned-returning flow with clean body still hoists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, CleanMintSrc, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    const source_file = &parse_result.source_file;

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", CleanMintSrc);
    defer reporter.deinit();

    const body = findFlowBodyIn(source_file.items).?;
    const as_arm = findArm(body, "as").?;

    try ast_transform.hoistInvariantLoopPrefix(arena_alloc, source_file, &reporter);

    // hoisted: `as` arm now begins at `mint`; the for rides an unnamed
    // continuation under it, and each keeps only the captured tail.
    try std.testing.expectEqualStrings("mint", invName(as_arm).?);
    try std.testing.expect(as_arm.continuations.len == 1);
    const next = @constCast(&as_arm.continuations[0]);
    try std.testing.expectEqualStrings("", next.branch);
    try std.testing.expectEqualStrings("for", invName(next).?);
    const each_arm = findArm(next, "each").?;
    try std.testing.expectEqualStrings("captured", invName(each_arm).?);
}

test "only a clean invariant std/tree constructor lifts with its disposal" {
    const cases = [_]struct { call: []const u8, arg: []const u8, lifts: bool }{
        .{ .call = "std/tree:mint(Node) { item: d }", .arg = "3", .lifts = true },
        .{ .call = "std/tree:mint(Node) { item: d }", .arg = "i", .lifts = false },
        .{ .call = "other/tree:mint(Node) { item: d }", .arg = "3", .lifts = false },
        .{ .call = "std/io:print.ln(\"x\"): _ |> std/tree:mint(Node) { item: d }", .arg = "3", .lifts = false },
    };
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const src = try std.fmt.allocPrint(alloc,
            \\~pub tor build {{ d: i64 }} -> *Node<owned!>
            \\
            \\~build = {s}: n -> n
            \\
            \\~pub tor inspect {{ t: *Node<*> }} -> i64
            \\~inspect = inspect(t): r -> r
            \\
            \\~capture {{ acc: 0[i64] }}
            \\! as g |> for(0..4)
            \\    ! each i |> build(d: {s}): t |> inspect(t): c |> std/tree:dispose(t): _ |> captured {{ acc: g.acc + c }}
            \\| captured res -> res
        , .{ case.call, case.arg });
        var parser = try Parser.init(alloc, src, "test.kz", &.{}, null);
        defer parser.deinit();
        var parsed = try parser.parse();
        defer parsed.deinit();
        var reporter = try errors.ErrorReporter.init(alloc, "test.kz", src);
        defer reporter.deinit();
        const program = &parsed.source_file;
        const start = findArm(findFlowBodyIn(program.items).?, "as").?;
        try std.testing.expectEqualStrings("for", invName(start).?);
        try ast_transform.hoistInvariantLoopPrefix(alloc, program, &reporter);
        try std.testing.expectEqualStrings(if (case.lifts) "build" else "for", invName(start).?);
        if (case.lifts) {
            const read = findArm(start, "").?;
            try std.testing.expectEqualStrings("inspect", invName(read).?);
            const loop = findArm(read, "").?;
            try std.testing.expectEqualStrings("for", invName(loop).?);
            try std.testing.expectEqualStrings("dispose", invName(findArm(loop, "done").?).?);
            try std.testing.expectEqualStrings("captured", invName(findArm(loop, "each").?).?);
        }
    }
}

// desugarChainPunThreading rewrites a punned arg's text (`n` → the minted
// `__thread_pun{N}` holder) and `{{ n }}` interpolations inside arg text.
// `parsed_expression` describes the ORIGINAL text — the pass must null it in
// the same breath (the comptime_eval.zig convention) or collapse-recursion
// and the worklist purity scan keep reading a parse of text that no longer
// exists.
const PunThreadSrc =
    \\~pub tor seed {} -> i64
    \\~pub tor bump { n: i64 } -> i64
    \\~pub tor report { msg: str } -> i64
    \\
    \\~run = seed(): n |> bump(n) |> bump(n) |> report("total {{ n }}") -> n
;

fn collectInvocations(
    cont: *ast.Continuation,
    leaf: []const u8,
    out: *std.ArrayList(*ast.Invocation),
    allocator: std.mem.Allocator,
) !void {
    if (cont.node) |*node| {
        switch (node.*) {
            .invocation => |*inv| {
                if (inv.path.segments.len > 0 and
                    std.mem.eql(u8, inv.path.segments[inv.path.segments.len - 1], leaf))
                {
                    try out.append(allocator, inv);
                }
            },
            .label_with_invocation => |*lwi| {
                if (lwi.invocation.path.segments.len > 0 and
                    std.mem.eql(u8, lwi.invocation.path.segments[lwi.invocation.path.segments.len - 1], leaf))
                {
                    try out.append(allocator, &lwi.invocation);
                }
            },
            else => {},
        }
    }
    for (@constCast(cont.continuations)) |*child| {
        try collectInvocations(child, leaf, out, allocator);
    }
}

test "chain-pun threading nulls parsed_expression on rewritten arg text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, PunThreadSrc, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    const source_file = &parse_result.source_file;

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", PunThreadSrc);
    defer reporter.deinit();

    // `~run = ...` parses as a flow item with impl_of set — findFlowBodyIn
    // only matches impl_of == null, so scan for the flow directly.
    var body: ?*ast.Continuation = null;
    for (source_file.items) |*item| {
        switch (item.*) {
            .flow => |*flow| {
                body = @constCast(&flow.body);
                break;
            },
            else => {},
        }
    }
    const flow_body = body.?;

    // Pre-desugar sanity: the pun arg and the interpolation arg both carry a
    // live parse cache — the fixture must populate what the pass drops.
    var bumps_pre = std.ArrayList(*ast.Invocation).empty;
    try collectInvocations(flow_body, "bump", &bumps_pre, arena_alloc);
    defer bumps_pre.deinit(arena_alloc);
    try std.testing.expectEqual(@as(usize, 2), bumps_pre.items.len);
    for (bumps_pre.items) |inv| {
        try std.testing.expect(inv.args.len == 1);
        try std.testing.expect(inv.args[0].parsed_expression != null);
    }
    var reports_pre = std.ArrayList(*ast.Invocation).empty;
    try collectInvocations(flow_body, "report", &reports_pre, arena_alloc);
    defer reports_pre.deinit(arena_alloc);
    try std.testing.expectEqual(@as(usize, 1), reports_pre.items.len);
    try std.testing.expect(reports_pre.items[0].args.len == 1);
    try std.testing.expect(std.mem.indexOf(u8, reports_pre.items[0].args[0].value, "{{") != null);

    try ast_transform.desugarChainPunThreading(arena_alloc, source_file, &reporter);

    var bumps = std.ArrayList(*ast.Invocation).empty;
    try collectInvocations(flow_body, "bump", &bumps, arena_alloc);
    defer bumps.deinit(arena_alloc);
    try std.testing.expectEqual(@as(usize, 2), bumps.items.len);
    // First step consumed the head binding itself (running == "n"), so its
    // arg text is unchanged-but-rewritten; the second reads the minted
    // holder — both parses describe text that no longer stands.
    for (bumps.items) |inv| {
        try std.testing.expect(inv.args.len == 1);
        try std.testing.expect(inv.args[0].parsed_expression == null);
    }
    try std.testing.expectEqualStrings("n", bumps.items[0].args[0].value);
    try std.testing.expect(std.mem.startsWith(u8, bumps.items[1].args[0].value, "__thread_pun"));

    var reports = std.ArrayList(*ast.Invocation).empty;
    try collectInvocations(flow_body, "report", &reports, arena_alloc);
    defer reports.deinit(arena_alloc);
    try std.testing.expectEqual(@as(usize, 1), reports.items.len);
    const report_arg = reports.items[0].args[0];
    try std.testing.expect(std.mem.indexOf(u8, report_arg.value, "{{ n") == null);
    try std.testing.expect(std.mem.indexOf(u8, report_arg.value, "__thread_pun") != null);
    try std.testing.expect(report_arg.parsed_expression == null);
}

// =============================================================================
// desugarPointfreeChains — declined nested chains stay linear, not 3^depth,
// and nested choke handlers keep their own dead-claim checks.
// =============================================================================

test "declined nested chains do not re-walk child arms exponentially" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    // 20 nested rounds where each arm sits between two unnamed steps, so
    // tryDesugarChain collects the nested arm before declining on the second
    // unnamed step. With eager recursion inside tryDesugarChain this walks
    // the subtree exponentially (2^depth); deferred recursion walks it once.
    var src = std.ArrayList(u8).empty;
    defer src.deinit(arena_alloc);
    try src.appendSlice(arena_alloc,
        \\~pub tor step { x: i64 }
        \\| ok i64
        \\| err
        \\
        \\~pub tor noop { x: i64 } -> i64
        \\
        \\~step(x: 0)
        \\
    );
    const depth: usize = 20;
    for (0..depth) |i| {
        for (0..i) |_| try src.appendSlice(arena_alloc, "    ");
        if (i + 1 < depth) {
            try src.print(arena_alloc,
                \\| ok r{d} |> step(x: r{d})
                \\
            , .{ i, i });
            for (0..i + 1) |_| try src.appendSlice(arena_alloc, "    ");
            try src.print(arena_alloc,
                \\|> step(x: r{d})
                \\
            , .{i});
        } else {
            try src.print(arena_alloc,
                \\| ok r{d} |> noop(x: r{d})
                \\
            , .{ i, i });
        }
    }
    var i: usize = depth;
    while (i > 0) {
        i -= 1;
        if (i + 1 < depth) {
            for (0..i + 1) |_| try src.appendSlice(arena_alloc, "    ");
            try src.print(arena_alloc,
                \\|> noop(x: r{d})
                \\
            , .{i});
        }
        for (0..i) |_| try src.appendSlice(arena_alloc, "    ");
        try src.appendSlice(arena_alloc, "| err |> noop(x: 0)\n");
    }

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, src.items, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    try std.testing.expect(!parser.reporter.hasErrors());

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", src.items);
    defer reporter.deinit();

    try ast_transform.desugarPointfreeChains(arena_alloc, &parse_result.source_file, &reporter);
    try std.testing.expect(!reporter.hasErrors());
}

test "choke arm under a declined chain still reports KORU021 on its own dead claim" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    const dead_claim_src =
        \\~pub tor step { x: i64 }
        \\| ok i64
        \\| err
        \\
        \\~pub tor noop { x: i64 } -> i64
        \\
        \\~step(x: 0)
        \\|> step(x: 1)
        \\|> step(x: 2)
        \\| ok r |> step(x: r)
        \\    |> step(x: 3)
        \\    | bogus |> noop(x: 0)
        \\| err |> noop(x: 0)
    ;

    const empty_flags: []const []const u8 = &.{};
    var parser = try Parser.init(arena_alloc, dead_claim_src, "test.kz", empty_flags, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    try std.testing.expect(!parser.reporter.hasErrors());

    var reporter = try errors.ErrorReporter.init(std.testing.allocator, "test.kz", dead_claim_src);
    defer reporter.deinit();

    try ast_transform.desugarPointfreeChains(arena_alloc, &parse_result.source_file, &reporter);
    try std.testing.expect(reporter.hasErrors());
    var saw_koru021 = false;
    for (reporter.errors.items) |e| {
        if (e.code == .KORU021) saw_koru021 = true;
    }
    try std.testing.expect(saw_koru021);
}

test "tail loop carries only the invariant tree result past disposal" {
    const cases = [_]struct { depth: []const u8 = "3", read: []const u8 = "root.?.value", update: []const u8 = "total + weight", lifts: bool = false }{
        .{ .lifts = true },
        .{ .depth = "i" },
        .{ .depth = "total" },
        .{ .read = "ambient" },
        .{ .read = "@as(i64, @intCast(@intFromPtr(root.?)))" },
        .{ .update = "total + 1" },
    };
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const src = try std.fmt.allocPrint(alloc,
            \\~pub tor grow {{ depth: i64 }} -> *Tree<owned!>
            \\~grow = std/tree:mint(Tree) {{ value: depth }}: n -> n
            \\~pub tor weigh {{ root: ?*Tree<*> }} -> i64
            \\~weigh = std/control:if(root != null)
            \\    | then -> {s}
            \\    | else -> 0
            \\~pub tor repeat {{ i: i64, total: i64 }} -> i64
            \\~repeat = std/control:if(i >= 7)
            \\    | then -> total
            \\    | else |> grow(depth: {s}): tree |> weigh(root: tree): weight
            \\           |> std/tree:dispose(tree): _ |> repeat(i: i + 1, total: {s}): result -> result
        , .{ case.read, case.depth, case.update });
        var parser = try Parser.init(alloc, src, "test.kz", &.{}, null);
        defer parser.deinit();
        var parsed = try parser.parse();
        defer parsed.deinit();
        var reporter = try errors.ErrorReporter.init(alloc, "test.kz", src);
        defer reporter.deinit();
        const program = &parsed.source_file;
        const before = program.items.len;
        try ast_transform.hoistInvariantLoopPrefix(alloc, program, &reporter);
        try std.testing.expectEqual(before + @as(usize, if (case.lifts) 2 else 0), program.items.len);
        if (!case.lifts) continue;
        const worker = &program.items[before + 1].flow;
        const again = findArm(@constCast(&worker.body), "else").?;
        try std.testing.expectEqualStrings("__koru_invariant_repeat", invName(again).?);
        try std.testing.expectEqualStrings("weight", again.node.?.invocation.args[2].value);
        try std.testing.expectEqualStrings("total", findArm(@constCast(&worker.body), "then").?.node.?.expression);
    }
}
