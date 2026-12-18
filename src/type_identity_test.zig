const std = @import("std");
const testing = std.testing;
const ast = @import("ast");
const ti = @import("type_identity");

fn mkModule(allocator: std.mem.Allocator, logical: []const u8, canon: []const u8, items: []const ast.Item) !ast.Item {
    return .{ .module_decl = .{
        .logical_name = try allocator.dupe(u8, logical),
        .canonical_path = try allocator.dupe(u8, canon),
        .items = items,
        .is_system = false,
    } };
}

fn mkImport(allocator: std.mem.Allocator, path: []const u8, local: ?[]const u8, resolved: ?[]const u8) !ast.Item {
    return .{ .import_decl = .{
        .path = try allocator.dupe(u8, path),
        .local_name = if (local) |l| try allocator.dupe(u8, l) else null,
        .resolved_canonical_path = if (resolved) |r| try allocator.dupe(u8, r) else null,
        .module = try allocator.dupe(u8, "input"),
    } };
}

/// A two-module graph: main imports `a/mod` and `b/mod` — BOTH resolving to
/// the same canonical file (the alias-invariance fixture).
fn graphWithAlias(a: std.mem.Allocator) !ti.ModuleGraph {
    var top = std.ArrayList(ast.Item){};
    try top.append(a, try mkImport(a, "a/mod", "a.mod", "/virtual/shared/mod.kz"));
    try top.append(a, try mkImport(a, "b/mod", "b.mod", "/virtual/shared/mod.kz"));
    try top.append(a, try mkModule(a, "a.mod", "/virtual/shared/mod.kz", &.{}));
    try top.append(a, try mkModule(a, "other", "/virtual/other/other.kz", &.{}));
    var prog = ast.Program{
        .items = try top.toOwnedSlice(a),
        .main_module_name = try a.dupe(u8, "input"),
        .entry_canonical_path = try a.dupe(u8, "/virtual/input.kz"),
        .allocator = a,
    };
    _ = &prog;
    return try ti.ModuleGraph.buildFromProgram(a, &prog);
}

test "alias invariance: two import spellings to one file resolve to one ModuleId" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const via_a = try ti.resolveType(a, "a/mod:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    const via_b = try ti.resolveType(a, "b/mod:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.baseEql(via_a, via_b));
    try testing.expect(ti.eql(via_a, via_b));
}

test "cross-module same-bare-name distinctness" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const shared = try ti.resolveType(a, "a/mod:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    const other = try ti.resolveType(a, "other:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(!ti.baseEql(shared, other));
}

test "primitive invariance: a bare scalar is never module-stamped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const in_a = try ti.resolveType(a, "string", null, null, ti.MAIN_MODULE_ID, &g, null);
    const in_b = try ti.resolveType(a, "string", null, null, 2, &g, null);
    try testing.expect(in_a.base == .primitive);
    try testing.expect(ti.eql(in_a, in_b));
    // Qualified primitives still resolve to .primitive unless a scope
    // declares the name — with no scope they are unresolved nominals.
    const unres = try ti.resolveType(a, "nope:string", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(unres.base == .primitive);
}

test "re-export alias chain: koru_ host alias canonicalizes to the origin module" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var top = std.ArrayList(ast.Item){};
    // mid module: `pub const Token = koru_origin.Token;` host re-export
    const mid_line = try a.dupe(u8, "pub const Token = koru_origin.Token;");
    var mid_items = std.ArrayList(ast.Item){};
    try mid_items.append(a, .{ .host_line = .{
        .content = mid_line,
        .module = try a.dupe(u8, "mid"),
    } });
    try top.append(a, try mkImport(a, "origin", "origin", "/virtual/origin/origin.kz"));
    try top.append(a, try mkModule(a, "origin", "/virtual/origin/origin.kz", &.{}));
    try top.append(a, try mkModule(a, "mid", "/virtual/mid/mid.kz", try mid_items.toOwnedSlice(a)));
    var prog = ast.Program{
        .items = try top.toOwnedSlice(a),
        .main_module_name = try a.dupe(u8, "input"),
        .allocator = a,
    };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);
    defer g.deinit();
    var scope = try ti.TypeScope.buildFromPrograms(a, &prog, null, &g);
    defer scope.deinit();
    const mid_id = g.moduleIdForLogicalName("mid").?;
    const origin_id = g.moduleIdForLogicalName("origin").?;
    const canon = scope.canonicalizeNominal(mid_id, "Token");
    try testing.expectEqual(origin_id, canon.module);
    try testing.expectEqualStrings("Token", canon.name);
}

test "bracket synthesis: Heap[i64] is Heap_i64; same name across modules is distinct" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const bracketed = try ti.resolveType(a, "a/mod:Heap[i64]", null, null, ti.MAIN_MODULE_ID, &g, null);
    const spelled = try ti.resolveType(a, "b/mod:Heap_i64", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(bracketed, spelled));
    const foreign = try ti.resolveType(a, "other:Heap_i64", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(!ti.baseEql(bracketed, foreign));
}

test "modifier placement invariance and optional fill" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const left = try ti.resolveType(a, "*a/mod:T", null, null, ti.MAIN_MODULE_ID, &g, null);
    const right = try ti.resolveType(a, "a/mod:*T", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(left, right));
    const both = try ti.resolveType(a, "?*a/mod:T", null, null, ti.MAIN_MODULE_ID, &g, null);
    const both_r = try ti.resolveType(a, "a/mod:?*T", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(both, both_r));
    const bare = try ti.resolveType(a, "a/mod:T", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(!ti.eql(left, bare));
    // Legacy double-stamp takes the rightmost qualifier.
    const stamped = try ti.resolveType(a, "input:*a/mod:T", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(stamped, left));
    // Fill: *T fills ?*T under allow_optional_wrap; never the reverse.
    try testing.expect(ti.baseCanFill(left, both, true));
    try testing.expect(!ti.baseCanFill(both, left, true));
}

test "phantom identity across aliases" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const pa = try ti.resolveType(a, "*a/mod:Sock<a/mod:open>", null, null, ti.MAIN_MODULE_ID, &g, null);
    const pb = try ti.resolveType(a, "*b/mod:Sock<b/mod:open>", null, null, ti.MAIN_MODULE_ID, &g, null);
    const pbare = try ti.resolveType(a, "*a/mod:Sock<open>", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(pa, pb));
    try testing.expect(ti.eql(pa, pbare));
    const foreign = try ti.resolveType(a, "*a/mod:Sock<other:open>", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(!ti.eql(pa, foreign));
}

test "redundant phantom qualifier across aliases" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const base = try ti.resolveType(a, "*a/mod:Tx", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.isRedundantPhantomQualifier(base, "b/mod:active", ti.MAIN_MODULE_ID, &g));
    try testing.expect(!ti.isRedundantPhantomQualifier(base, "other:active", ti.MAIN_MODULE_ID, &g));
    try testing.expect(!ti.isRedundantPhantomQualifier(base, "active", ti.MAIN_MODULE_ID, &g));
}

test "wildcard, scoped confinement, plain, and union phantom matching" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const base = try ti.resolveType(a, "a/mod:Sock", null, null, ti.MAIN_MODULE_ID, &g, null);
    // Plain param accepts only no-qualifier.
    try testing.expect(try ti.phantomMatchesParam(a, null, null, base, ti.MAIN_MODULE_ID, &g));
    const q = (try ti.resolveType(a, "a/mod:Sock<a/mod:open>", null, null, ti.MAIN_MODULE_ID, &g, null)).qual;
    try testing.expect(!try ti.phantomMatchesParam(a, q, null, base, ti.MAIN_MODULE_ID, &g));
    // <*> accepts plain and any state.
    try testing.expect(try ti.phantomMatchesParam(a, null, "*", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(try ti.phantomMatchesParam(a, q, "*", base, ti.MAIN_MODULE_ID, &g));
    // Concrete match across alias.
    try testing.expect(try ti.phantomMatchesParam(a, q, "b/mod:open", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(!try ti.phantomMatchesParam(a, q, "a/mod:closed", base, ti.MAIN_MODULE_ID, &g));
    // Union: any member matches; a `*` member is the wildcard.
    try testing.expect(try ti.phantomMatchesParam(a, q, "a/mod:closed|b/mod:open", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(try ti.phantomMatchesParam(a, q, "a/mod:closed|*", base, ti.MAIN_MODULE_ID, &g));
    // @scoped confinement: a scoped provided state requires @scoped expected.
    const qs = (try ti.resolveType(a, "a/mod:Sock<a/mod:alloc@scoped>", null, null, ti.MAIN_MODULE_ID, &g, null)).qual;
    try testing.expect(!try ti.phantomMatchesParam(a, qs, "a/mod:alloc", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(try ti.phantomMatchesParam(a, qs, "a/mod:alloc@scoped", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(!try ti.phantomMatchesParam(a, qs, "*", base, ti.MAIN_MODULE_ID, &g));
    try testing.expect(try ti.phantomMatchesParam(a, qs, "*@scoped", base, ti.MAIN_MODULE_ID, &g));
}

test "intrinsic name with explicit qualifier resolves to nominal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const q = try ti.resolveType(a, "*a/mod:File", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(q.base == .nominal);
    try testing.expectEqual(@as(ti.ModuleId, 1), q.base.nominal.module);
    const bare = try ti.resolveType(a, "File", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(bare.base == .primitive);
    // A scope declaring File in the writing module makes bare nominal too.
    var top = std.ArrayList(ast.Item){};
    try top.append(a, try mkModule(a, "fs", "/virtual/fs/fs.kz", &.{}));
    const fs_line = try a.dupe(u8, "pub const File = struct { h: i32 };");
    var fs_items = std.ArrayList(ast.Item){};
    try fs_items.append(a, .{ .host_line = .{ .content = fs_line, .module = try a.dupe(u8, "fs") } });
    var top2 = std.ArrayList(ast.Item){};
    try top2.append(a, try mkModule(a, "fs", "/virtual/fs/fs.kz", try fs_items.toOwnedSlice(a)));
    _ = &top;
    var prog2 = ast.Program{ .items = try top2.toOwnedSlice(a), .main_module_name = try a.dupe(u8, "input"), .allocator = a };
    var g2 = try ti.ModuleGraph.buildFromProgram(a, &prog2);
    defer g2.deinit();
    var scope2 = try ti.TypeScope.buildFromPrograms(a, &prog2, null, &g2);
    defer scope2.deinit();
    const fs_id = g2.moduleIdForLogicalName("fs").?;
    const in_fs = try ti.resolveType(a, "File", null, null, fs_id, &g2, &scope2);
    try testing.expect(in_fs.base == .nominal);
    try testing.expectEqual(fs_id, in_fs.base.nominal.module);
    const qualified = try ti.resolveType(a, "*fs:File", null, null, ti.MAIN_MODULE_ID, &g2, &scope2);
    try testing.expect(ti.baseEql(in_fs, qualified) == false); // mods differ (* vs bare)
    try testing.expect(ti.baseOnlyEql(in_fs, qualified));
}

test "baseEql distinguishes modifier stacks; string == []const u8" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try graphWithAlias(a);
    defer g.deinit();
    const ptr = try ti.resolveType(a, "*a/mod:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    const bare = try ti.resolveType(a, "a/mod:Handle", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(!ti.baseEql(ptr, bare));
    try testing.expect(ti.baseOnlyEql(ptr, bare));
    const s1 = try ti.resolveType(a, "string", null, null, ti.MAIN_MODULE_ID, &g, null);
    const s2 = try ti.resolveType(a, "[]const u8", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.baseEql(s1, s2));
}

test "bracket + colon rewrite compose: b/list:List[i64]" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var top = std.ArrayList(ast.Item){};
    try top.append(a, try mkImport(a, "b/list", "b.list", "/virtual/list/index.kz"));
    try top.append(a, try mkModule(a, "list", "/virtual/list/index.kz", &.{}));
    var prog = ast.Program{ .items = try top.toOwnedSlice(a), .main_module_name = try a.dupe(u8, "input"), .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);
    defer g.deinit();
    const bracket = try ti.resolveType(a, "b/list:List[i64]", null, null, ti.MAIN_MODULE_ID, &g, null);
    const spelled = try ti.resolveType(a, "list:List_i64", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(ti.eql(bracket, spelled));
}

test "TypeId.deinit frees on a GPA" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var top = std.ArrayList(ast.Item){};
    try top.append(a, try mkImport(a, "a/mod", "a.mod", "/virtual/shared/mod.kz"));
    try top.append(a, try mkModule(a, "a.mod", "/virtual/shared/mod.kz", &.{}));
    var prog = ast.Program{ .items = try top.toOwnedSlice(a), .main_module_name = try a.dupe(u8, "input"), .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(testing.allocator, &prog);
    defer g.deinit();
    const t = try ti.resolveType(testing.allocator, "*a/mod:Sock<a/mod:open@scoped>", null, null, ti.MAIN_MODULE_ID, &g, null);
    t.deinit(testing.allocator);
}

test "bare nominal adopts phantom's declared home; writer-declared stays home" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // M_pend declares Pending; input writes bare `*Pending<app/lib/pend:open!>`.
    const pend_line = try a.dupe(u8, "pub const Pending = struct { id: i64 };");
    var pend_items = std.ArrayList(ast.Item){};
    try pend_items.append(a, .{ .host_line = .{ .content = pend_line, .module = try a.dupe(u8, "app.lib.pend") } });
    var top = std.ArrayList(ast.Item){};
    try top.append(a, try mkImport(a, "app/lib/pend", "app.lib.pend", "/virtual/pend/index.kz"));
    try top.append(a, try mkModule(a, "app.lib.pend", "/virtual/pend/index.kz", try pend_items.toOwnedSlice(a)));
    var prog = ast.Program{ .items = try top.toOwnedSlice(a), .main_module_name = try a.dupe(u8, "input"), .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);
    defer g.deinit();
    var sc = try ti.TypeScope.buildFromPrograms(a, &prog, null, &g);
    defer sc.deinit();
    const pend_id = g.moduleIdForLogicalName("app.lib.pend").?;
    const t = try ti.resolveType(a, "*Pending", null, "app/lib/pend:open!", ti.MAIN_MODULE_ID, &g, &sc);
    try testing.expect(t.base == .nominal);
    try testing.expectEqual(pend_id, t.base.nominal.module);
    // Unique-declaring-module rule without a phantom qualifier.
    const t2 = try ti.resolveType(a, "*Pending", null, null, ti.MAIN_MODULE_ID, &g, &sc);
    try testing.expectEqual(pend_id, t2.base.nominal.module);
    // Two declarers: alpha's own Handle wins in alpha, never collapses to beta.
    const hline = try a.dupe(u8, "pub const Handle = struct { id: i64 };");
    var alpha_items = std.ArrayList(ast.Item){};
    try alpha_items.append(a, .{ .host_line = .{ .content = hline, .module = try a.dupe(u8, "alpha") } });
    var beta_items = std.ArrayList(ast.Item){};
    try beta_items.append(a, .{ .host_line = .{ .content = hline, .module = try a.dupe(u8, "beta") } });
    var top2 = std.ArrayList(ast.Item){};
    try top2.append(a, try mkModule(a, "alpha", "/virtual/alpha.kz", try alpha_items.toOwnedSlice(a)));
    try top2.append(a, try mkModule(a, "beta", "/virtual/beta.kz", try beta_items.toOwnedSlice(a)));
    var prog2 = ast.Program{ .items = try top2.toOwnedSlice(a), .main_module_name = try a.dupe(u8, "input"), .allocator = a };
    var g2 = try ti.ModuleGraph.buildFromProgram(a, &prog2);
    defer g2.deinit();
    var sc2 = try ti.TypeScope.buildFromPrograms(a, &prog2, null, &g2);
    defer sc2.deinit();
    const alpha_id = g2.moduleIdForLogicalName("alpha").?;
    const beta_id = g2.moduleIdForLogicalName("beta").?;
    const ha = try ti.resolveType(a, "*Handle", null, null, alpha_id, &g2, &sc2);
    try testing.expectEqual(alpha_id, ha.base.nominal.module);
    const hb = try ti.resolveType(a, "*Handle", null, null, beta_id, &g2, &sc2);
    try testing.expectEqual(beta_id, hb.base.nominal.module);
    try testing.expect(!ti.eql(ha, hb));
    // In `input`, `Handle` has two declarers — stays writer-scoped, not beta's.
    const hx = try ti.resolveType(a, "*Handle", null, null, ti.MAIN_MODULE_ID, &g2, &sc2);
    try testing.expectEqual(ti.MAIN_MODULE_ID, hx.base.nominal.module);
}

test "canonicalizeDiskPath unifies a symlink and its target" {
    const mr = @import("module_resolver");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makeDir("lib");
    try tmp.dir.writeFile(.{ .sub_path = "lib/mod.kz", .data = "// x" });
    const tmp_path = try tmp.dir.realpathAlloc(a, ".");
    const via_target = try std.fs.path.join(a, &.{ tmp_path, "lib", "mod.kz" });
    const via_link = try std.fs.path.join(a, &.{ tmp_path, "mod.kz" });
    std.posix.symlink(via_target, via_link) catch |err| {
        if (err == error.AccessDenied or err == error.NotDir) return error.SkipZigTest;
        return err;
    };
    const c1 = try mr.canonicalizeDiskPath(a, via_target);
    const c2 = try mr.canonicalizeDiskPath(a, via_link);
    try testing.expectEqualStrings(c1, c2);
}

test "resolveType preserves sentinel slice and array modifiers without splitting on bracket colon" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = ast.Program{ .items = &.{}, .main_module_name = "input", .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);

    const zslice = try ti.resolveType(a, "[:0]u8", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(zslice.base == .primitive);
    try testing.expectEqualStrings("u8", zslice.base.primitive);
    try testing.expectEqualStrings("[:0]", zslice.mods.inner_mods);

    const arr = try ti.resolveType(a, "*const [3]i32", null, null, ti.MAIN_MODULE_ID, &g, null);
    try testing.expect(arr.base == .primitive);
    try testing.expectEqualStrings("i32", arr.base.primitive);
    try testing.expectEqualStrings("*const [3]", arr.mods.inner_mods);
    const disp = try ti.formatBaseDisplay(a, arr.base, arr.mods, &g);
    try testing.expectEqualStrings("*const [3]i32", disp);
}

test "resolveType and TypeScope unify @import(\"root\").koru_... re-exports and inline refs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const interp_items = [_]ast.Item{
        .{ .host_line = .{ .content = "pub const DispatchFn = *const fn () void;\npub const Value = union(enum) { int: i64 };", .location = .{ .file = "test.kz", .line = 1, .column = 1 } } },
    };
    const runtime_items = [_]ast.Item{
        .{ .host_line = .{ .content = "pub const DispatchFn = @import(\"root\").koru_std.koru_interpreter.DispatchFn;", .location = .{ .file = "test.kz", .line = 1, .column = 1 } } },
    };
    const items = [_]ast.Item{
        .{ .module_decl = .{ .logical_name = "std.interpreter", .canonical_path = "/std/interpreter.kz", .items = &interp_items, .is_system = true } },
        .{ .module_decl = .{ .logical_name = "std.runtime", .canonical_path = "/std/runtime.kz", .items = &runtime_items, .is_system = true } },
    };
    const prog = ast.Program{ .items = &items, .main_module_name = "input", .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);
    var sc = try ti.TypeScope.buildFromPrograms(a, &prog, null, &g);

    const d1 = try ti.resolveType(a, "std/interpreter:DispatchFn", null, null, ti.MAIN_MODULE_ID, &g, &sc);
    const d2 = try ti.resolveType(a, "std/runtime:DispatchFn", null, null, ti.MAIN_MODULE_ID, &g, &sc);
    try testing.expect(ti.baseEql(d1, d2));

    const v1 = try ti.resolveType(a, "std/interpreter:Value", null, null, ti.MAIN_MODULE_ID, &g, &sc);
    const v2 = try ti.resolveType(a, "@import(\"root\").koru_std.koru_interpreter.Value", null, null, ti.MAIN_MODULE_ID, &g, &sc);
    try testing.expect(ti.baseEql(v1, v2));
}

test "resolveType adopts phantom home for compiler-intrinsic names declared in a user module" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lib_items = [_]ast.Item{
        .{ .host_line = .{ .content = "pub const Item = struct { n: f64 };", .location = .{ .file = "lib.kz", .line = 1, .column = 1 } } },
    };
    const items = [_]ast.Item{
        .{ .module_decl = .{ .logical_name = "app.lib", .canonical_path = "/proj/lib.kz", .items = &lib_items, .is_system = false } },
    };
    const prog = ast.Program{ .items = &items, .main_module_name = "input", .allocator = a };
    var g = try ti.ModuleGraph.buildFromProgram(a, &prog);
    var sc = try ti.TypeScope.buildFromPrograms(a, &prog, null, &g);

    const oblig = try ti.resolveType(a, "*Item", null, "app.lib:live", ti.MAIN_MODULE_ID, &g, &sc);
    const field = try ti.resolveType(a, "*Item", "app.lib", null, ti.MAIN_MODULE_ID, &g, &sc);
    try testing.expect(ti.baseEql(oblig, field));
}
