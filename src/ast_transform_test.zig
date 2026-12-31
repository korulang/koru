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
