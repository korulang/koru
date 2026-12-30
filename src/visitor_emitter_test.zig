const std = @import("std");
const testing = std.testing;
const ast = @import("ast");
const emitter_helpers = @import("emitter_helpers");
const VisitorEmitter = @import("visitor_emitter").VisitorEmitter;
const tap_registry_module = @import("tap_registry");
const type_registry_module = @import("type_registry");

// ============================================================================
// VISITOR-BASED ORCHESTRATION TESTS
// These test the high-level visitor that orchestrates emission
// ============================================================================

test "the CRC dispatch floor is specific to the standard checksum" {
    const floor = emitter_helpers.parallelCrcFloor;
    try testing.expectEqual(@as(?u32, 163840), floor(.{ .module_qualifier = "std.compress", .segments = &.{"crc32"} }));
    try testing.expect(floor(.{ .segments = &.{"crc32"} }) == null);
    try testing.expect(floor(.{ .module_qualifier = "other", .segments = &.{"crc32"} }) == null);
    try testing.expect(floor(.{ .module_qualifier = "std.compress", .segments = &.{"gzip"} }) == null);
    try testing.expect(floor(.{ .module_qualifier = "std.compress", .segments = &.{ "crc32", "other" } }) == null);
}

test "visitor emits only user code, not compiler infrastructure" {
    // This is the KEY test - the whole reason for this refactor
    // Given an AST with:
    // - compiler.emit.zig event (with [compiler] annotation)
    // - user's hello event (without annotation)
    //
    // Should emit ONLY the user code (hello event)
    // Should NOT emit compiler.* items

    // 16 KB, not 4 KB, and the number has a reason. This emitter writes the
    // program PREAMBLE — the allocator spine and the leak check — before it
    // writes anything this test is about, and that preamble measured 2,965
    // bytes before `koru_leak_check` was extracted into it. At 4,096 the
    // headroom over scaffolding nobody here is asserting on was under a third,
    // and adding ten lines to the preamble broke a test about EVENT ORDERING
    // with `error.BufferOverflow` — a failure that names neither the preamble
    // nor the size. A fixed buffer sized just above today's output turns every
    // future preamble line into an unrelated-looking red.
    var buffer: [32768]u8 = undefined;
    var code_emitter = emitter_helpers.CodeEmitter.init(&buffer);

    // Create compiler event with [compiler] annotation
    var compiler_input_fields = [_]ast.Field{
        .{ .name = "ast", .type = "ProgramAST", .is_file = false, .is_embed_file = false, .is_source = false, .phantom = null, .expression = null, .expression_str = null, .owns_expression = false },
    };
    var compiler_output_fields = [_]ast.Field{
        .{ .name = "code", .type = "[]const u8", .is_file = false, .is_embed_file = false, .is_source = false, .phantom = null, .expression = null, .expression_str = null, .owns_expression = false },
    };
    var compiler_branches = [_]ast.Branch{
        .{ .name = "emitted", .payload = .{ .fields = &compiler_output_fields }, .is_optional = false },
    };
    const compiler_event = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{ "compiler", "emit", "zig" }) },
        .input = .{ .fields = &compiler_input_fields },
        .branches = &compiler_branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{"compiler"}), // [compiler] annotation
        .location = .{ .line = 1, .column = 0, .file = "compiler_bootstrap.kz" },
        .module = "compiler_bootstrap",
    };

    // Create user event WITHOUT [compiler] annotation
    var user_fields = [_]ast.Field{};
    var user_output_fields = [_]ast.Field{};
    var user_branches = [_]ast.Branch{
        .{ .name = "done", .payload = .{ .fields = &user_output_fields }, .is_optional = false },
    };
    const user_event = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{"hello"}) },
        .input = .{ .fields = &user_fields },
        .branches = &user_branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{}), // NO annotation
        .location = .{ .line = 1, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    // Create AST with both events
    var items = [_]ast.Item{
        .{ .event_decl = compiler_event },
        .{ .event_decl = user_event },
    };
    const source_file = ast.Program{
        .items = &items,
        .module_annotations = &[_][]const u8{},
        .allocator = testing.allocator,
    };

    // Emit using visitor (with empty tap registry and type registry)
    var tap_registry = tap_registry_module.TapRegistry.init(testing.allocator);
    defer tap_registry.deinit();
    var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
    defer type_registry.deinit();
    var visitor_emitter = VisitorEmitter.init(testing.allocator, &code_emitter, &items, &tap_registry, &type_registry, .all);
    try visitor_emitter.emit(&source_file);

    const output = code_emitter.getOutput();

    // Should contain user event
    try testing.expect(std.mem.indexOf(u8, output, "hello_event") != null);

    // Should NOT contain compiler event struct (word "compiler" may appear in tap comments)
    try testing.expect(std.mem.indexOf(u8, output, "compiler_emit_zig_event") == null);
    try testing.expect(std.mem.indexOf(u8, output, "emit_zig_event") == null);
}

test "visitor filters out host_lines from compiler_bootstrap module" {
    // Host lines like "const emitter_lib = @import(\"emitter\");"
    // that come from compiler_bootstrap.kz should be filtered out

    // 16 KB, not 4 KB, and the number has a reason. This emitter writes the
    // program PREAMBLE — the allocator spine and the leak check — before it
    // writes anything this test is about, and that preamble measured 2,965
    // bytes before `koru_leak_check` was extracted into it. At 4,096 the
    // headroom over scaffolding nobody here is asserting on was under a third,
    // and adding ten lines to the preamble broke a test about EVENT ORDERING
    // with `error.BufferOverflow` — a failure that names neither the preamble
    // nor the size. A fixed buffer sized just above today's output turns every
    // future preamble line into an unrelated-looking red.
    var buffer: [32768]u8 = undefined;
    var code_emitter = emitter_helpers.CodeEmitter.init(&buffer);

    // Create host_line from compiler_bootstrap (should be filtered)
    const compiler_host_line = ast.HostLine{
        .content = "const emitter_lib = @import(\"emitter\");",
        .location = .{ .line = 10, .column = 0, .file = "compiler_bootstrap.kz" },
        .module = "compiler_bootstrap",
    };

    // Create host_line from user code (should be preserved)
    const user_host_line = ast.HostLine{
        .content = "const std = @import(\"std\");",
        .location = .{ .line = 1, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    // Create AST with both host lines
    var items = [_]ast.Item{
        .{ .host_line = compiler_host_line },
        .{ .host_line = user_host_line },
    };
    const source_file = ast.Program{
        .items = &items,
        .module_annotations = &[_][]const u8{},
        .allocator = testing.allocator,
    };

    // Emit using visitor (with empty tap registry and type registry)
    var tap_registry = tap_registry_module.TapRegistry.init(testing.allocator);
    defer tap_registry.deinit();
    var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
    defer type_registry.deinit();
    var visitor_emitter = VisitorEmitter.init(testing.allocator, &code_emitter, &items, &tap_registry, &type_registry, .all);
    try visitor_emitter.emit(&source_file);

    const output = code_emitter.getOutput();

    // Should contain user host_line
    try testing.expect(std.mem.indexOf(u8, output, "const std = @import(\"std\");") != null);

    // Should NOT contain compiler_bootstrap host_line
    try testing.expect(std.mem.indexOf(u8, output, "emitter_lib") == null);
}

test "visitor preserves host_lines from user code" {
    // Host lines like "const std = @import(\"std\");"
    // from user's input.kz should be preserved

    // 16 KB, not 4 KB, and the number has a reason. This emitter writes the
    // program PREAMBLE — the allocator spine and the leak check — before it
    // writes anything this test is about, and that preamble measured 2,965
    // bytes before `koru_leak_check` was extracted into it. At 4,096 the
    // headroom over scaffolding nobody here is asserting on was under a third,
    // and adding ten lines to the preamble broke a test about EVENT ORDERING
    // with `error.BufferOverflow` — a failure that names neither the preamble
    // nor the size. A fixed buffer sized just above today's output turns every
    // future preamble line into an unrelated-looking red.
    var buffer: [32768]u8 = undefined;
    var code_emitter = emitter_helpers.CodeEmitter.init(&buffer);

    // Create multiple host_lines from user code
    const user_host_line1 = ast.HostLine{
        .content = "const std = @import(\"std\");",
        .location = .{ .line = 1, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    const user_host_line2 = ast.HostLine{
        .content = "const my_lib = @import(\"my_lib\");",
        .location = .{ .line = 2, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    // Create AST with user host lines
    var items = [_]ast.Item{
        .{ .host_line = user_host_line1 },
        .{ .host_line = user_host_line2 },
    };
    const source_file = ast.Program{
        .items = &items,
        .module_annotations = &[_][]const u8{},
        .allocator = testing.allocator,
    };

    // Emit using visitor (with empty tap registry and type registry)
    var tap_registry = tap_registry_module.TapRegistry.init(testing.allocator);
    defer tap_registry.deinit();
    var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
    defer type_registry.deinit();
    var visitor_emitter = VisitorEmitter.init(testing.allocator, &code_emitter, &items, &tap_registry, &type_registry, .all);
    try visitor_emitter.emit(&source_file);

    const output = code_emitter.getOutput();

    // Should contain both user host_lines
    try testing.expect(std.mem.indexOf(u8, output, "const std = @import(\"std\");") != null);
    try testing.expect(std.mem.indexOf(u8, output, "const my_lib = @import(\"my_lib\");") != null);
}

test "visitor emits events in correct order" {
    // Events should be emitted in the order they appear in user code

    // 16 KB, not 4 KB, and the number has a reason. This emitter writes the
    // program PREAMBLE — the allocator spine and the leak check — before it
    // writes anything this test is about, and that preamble measured 2,965
    // bytes before `koru_leak_check` was extracted into it. At 4,096 the
    // headroom over scaffolding nobody here is asserting on was under a third,
    // and adding ten lines to the preamble broke a test about EVENT ORDERING
    // with `error.BufferOverflow` — a failure that names neither the preamble
    // nor the size. A fixed buffer sized just above today's output turns every
    // future preamble line into an unrelated-looking red.
    var buffer: [32768]u8 = undefined;
    var code_emitter = emitter_helpers.CodeEmitter.init(&buffer);

    // Create three events in specific order
    var empty_fields = [_]ast.Field{};
    var empty_branches = [_]ast.Branch{
        .{ .name = "done", .payload = .{ .fields = &empty_fields }, .is_optional = false },
    };

    const event1 = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{"first"}) },
        .input = .{ .fields = &empty_fields },
        .branches = &empty_branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{}),
        .location = .{ .line = 1, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    const event2 = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{"second"}) },
        .input = .{ .fields = &empty_fields },
        .branches = &empty_branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{}),
        .location = .{ .line = 5, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    const event3 = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{"third"}) },
        .input = .{ .fields = &empty_fields },
        .branches = &empty_branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{}),
        .location = .{ .line = 10, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    // Create AST with events in order
    var items = [_]ast.Item{
        .{ .event_decl = event1 },
        .{ .event_decl = event2 },
        .{ .event_decl = event3 },
    };
    const source_file = ast.Program{
        .items = &items,
        .module_annotations = &[_][]const u8{},
        .allocator = testing.allocator,
    };

    // Emit using visitor (with empty tap registry and type registry)
    var tap_registry = tap_registry_module.TapRegistry.init(testing.allocator);
    defer tap_registry.deinit();
    var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
    defer type_registry.deinit();
    var visitor_emitter = VisitorEmitter.init(testing.allocator, &code_emitter, &items, &tap_registry, &type_registry, .all);
    try visitor_emitter.emit(&source_file);

    const output = code_emitter.getOutput();

    // Find positions of each event in output
    const first_pos = std.mem.indexOf(u8, output, "first_event") orelse return error.TestFailed;
    const second_pos = std.mem.indexOf(u8, output, "second_event") orelse return error.TestFailed;
    const third_pos = std.mem.indexOf(u8, output, "third_event") orelse return error.TestFailed;

    // Verify they appear in the correct order
    try testing.expect(first_pos < second_pos);
    try testing.expect(second_pos < third_pos);
}

test "visitor handles modules correctly" {
    // Test that modules are emitted as nested structs

    // TODO: Implement when visitor exists
    return error.SkipZigTest;
}

test "visitor handles flows with label loops" {
    // Test emission of ~#label syntax and @label jumps

    // TODO: Implement when visitor exists
    return error.SkipZigTest;
}

test "visitor emits complete valid program" {
    // End-to-end test: given a simple program AST,
    // emit complete valid Zig code that compiles

    // 16 KB, not 4 KB, and the number has a reason. This emitter writes the
    // program PREAMBLE — the allocator spine and the leak check — before it
    // writes anything this test is about, and that preamble measured 2,965
    // bytes before `koru_leak_check` was extracted into it. At 4,096 the
    // headroom over scaffolding nobody here is asserting on was under a third,
    // and adding ten lines to the preamble broke a test about EVENT ORDERING
    // with `error.BufferOverflow` — a failure that names neither the preamble
    // nor the size. A fixed buffer sized just above today's output turns every
    // future preamble line into an unrelated-looking red.
    var buffer: [32768]u8 = undefined;
    var code_emitter = emitter_helpers.CodeEmitter.init(&buffer);

    // Create a simple complete program:
    // - host_line for imports
    // - simple event with no inputs
    const host_line = ast.HostLine{
        .content = "const std = @import(\"std\");",
        .location = .{ .line = 1, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    var empty_fields = [_]ast.Field{};
    var branches = [_]ast.Branch{
        .{ .name = "done", .payload = .{ .fields = &empty_fields }, .is_optional = false },
    };
    const simple_event = ast.EventDecl{
        .path = .{ .module_qualifier = null, .segments = @constCast(&[_][]const u8{"hello"}) },
        .input = .{ .fields = &empty_fields },
        .branches = &branches,
        .is_public = true,
        .is_implicit_flow = false,
        .annotations = @constCast(&[_][]const u8{}),
        .location = .{ .line = 3, .column = 0, .file = "input.kz" },
        .module = "input",
    };

    // Create AST
    var items = [_]ast.Item{
        .{ .host_line = host_line },
        .{ .event_decl = simple_event },
    };
    const source_file = ast.Program{
        .items = &items,
        .module_annotations = &[_][]const u8{},
        .allocator = testing.allocator,
    };

    // Emit using visitor (with empty tap registry and type registry)
    var tap_registry = tap_registry_module.TapRegistry.init(testing.allocator);
    defer tap_registry.deinit();
    var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
    defer type_registry.deinit();
    var visitor_emitter = VisitorEmitter.init(testing.allocator, &code_emitter, &items, &tap_registry, &type_registry, .all);
    try visitor_emitter.emit(&source_file);

    const output = code_emitter.getOutput();

    // Verify output contains expected elements
    try testing.expect(std.mem.indexOf(u8, output, "const std = @import(\"std\");") != null);
    try testing.expect(std.mem.indexOf(u8, output, "hello_event") != null);
    try testing.expect(std.mem.indexOf(u8, output, "done") != null);
}

// ============================================================================
// CodeEmitter.writeZigStringLiteral
// Annotations like `build("cortex_m4")` and other user-supplied strings get
// embedded into generated Zig string literals; quotes/backslashes/control
// chars must be escaped or the emitted Zig fails to parse.
// ============================================================================

test "writeZigStringLiteral: plain ascii passes through" {
    var buffer: [128]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    try ce.writeZigStringLiteral("hello");
    try testing.expectEqualStrings("\"hello\"", ce.getOutput());
}

test "writeZigStringLiteral: escapes inner double quotes" {
    var buffer: [128]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    try ce.writeZigStringLiteral("build(\"cortex_m4\")");
    try testing.expectEqualStrings("\"build(\\\"cortex_m4\\\")\"", ce.getOutput());
}

test "writeZigStringLiteral: escapes backslash and control chars" {
    var buffer: [128]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    try ce.writeZigStringLiteral("a\\b\nc\rd\te");
    try testing.expectEqualStrings("\"a\\\\b\\nc\\rd\\te\"", ce.getOutput());
}

test "writeZigStringLiteral: empty string" {
    var buffer: [16]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    try ce.writeZigStringLiteral("");
    try testing.expectEqualStrings("\"\"", ce.getOutput());
}

// ============================================================================
// AST-TYPE PREFIXING — the alias decides, and it should not
// ============================================================================
//
// `writeFieldType` rewrites bare AST type names to `__koru_ast.<Type>`, and
// skips the rewrite when the text already contains "ast." — a SUBSTRING test,
// not a check of what the module was actually imported as. So the rewrite is
// governed by the spelling of the caller's alias:
//
//     const ast     = @import("ast");   ->  "ast.Flow"      untouched, compiles
//     const ast_mod = @import("ast");   ->  "ast_mod.Flow"  becomes
//                                          "ast_mod.__koru_ast.Flow", which does not
//
// Both name the same module. `koru_std/runtime.kz` used the second spelling and
// could not declare a tor returning a Flow until it was renamed to match
// `interpreter.kz` (2026-08-07). Nothing warns; the failure surfaces as a Zig
// error in generated code naming a member the ast module does not have.
//
// Both tests below pin CURRENT behaviour, so the trap is visible and a fix has
// to come here and say so. The second one is the defect.

test "writeFieldType: an `ast`-spelled alias is left alone" {
    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "flow", .type = "*const ast.Flow" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*const ast.Flow", ce.getOutput());
}

test "writeFieldType: any other alias for the same module is mangled" {
    // Documents the defect rather than endorsing it — see the block comment.
    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "flow", .type = "*const ast_mod.Flow" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*const ast_mod.__koru_ast.Flow", ce.getOutput());
}

test "writeFieldType: a bare host type qualifies to its declaring module" {
    var homes = type_registry_module.HostTypeHomes.init(testing.allocator);
    defer homes.deinit();
    try homes.put("Token", "app.holder");
    emitter_helpers.host_type_homes = &homes;
    defer emitter_helpers.host_type_homes = null;

    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "t", .type = "*Token" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*koru_app.koru_holder.Token", ce.getOutput());
}

test "writeFieldType: a top-level host type stays bare" {
    var homes = type_registry_module.HostTypeHomes.init(testing.allocator);
    defer homes.deinit();
    try homes.put("Token", "");
    emitter_helpers.host_type_homes = &homes;
    defer emitter_helpers.host_type_homes = null;

    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "t", .type = "*Token" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*Token", ce.getOutput());
}

test "writeFieldType: module-local bare resolves to the WRITING module, not the first-wins home" {
    // The yyjson repro as a unit: two providers of `Value`; the homes map's
    // first-wins winner is the module collected first (interpreter). The
    // writer (yyjson) declares the name itself, so its bare `*Value` must emit
    // against ITS OWN declaration — import order must not rewrite a bystander
    // module's signatures.
    var homes = type_registry_module.HostTypeHomes.init(testing.allocator);
    defer homes.deinit();
    try homes.put("Value", "std.interpreter");
    emitter_helpers.host_type_homes = &homes;
    defer emitter_helpers.host_type_homes = null;

    var sites = type_registry_module.HostTypeDeclSites.init(testing.allocator);
    defer type_registry_module.deinitHostTypeDeclSites(testing.allocator, &sites);
    for ([_][]const u8{ "std.interpreter", "koru.yyjson" }) |mod| {
        const gop = try sites.getOrPut("Value");
        if (!gop.found_existing) gop.value_ptr.* = try std.ArrayList([]const u8).initCapacity(testing.allocator, 0);
        try gop.value_ptr.append(testing.allocator, mod);
    }
    emitter_helpers.host_type_decl_sites = &sites;
    defer emitter_helpers.host_type_decl_sites = null;
    emitter_helpers.current_writer_module = "koru.yyjson";
    defer emitter_helpers.current_writer_module = null;

    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "doc", .type = "*Value" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*koru_koru.koru_yyjson.Value", ce.getOutput());
}

test "writeFieldType: a top-level writer's own declaration keeps the bare spelling" {
    // Top level declares `Token` AND a module does: the top-level spelling
    // wins a collision, and the top-level writer emits bare (file scope).
    var homes = type_registry_module.HostTypeHomes.init(testing.allocator);
    defer homes.deinit();
    try homes.put("Token", "");
    emitter_helpers.host_type_homes = &homes;
    defer emitter_helpers.host_type_homes = null;

    var sites = type_registry_module.HostTypeDeclSites.init(testing.allocator);
    defer type_registry_module.deinitHostTypeDeclSites(testing.allocator, &sites);
    for ([_][]const u8{ "", "app.holder" }) |mod| {
        const gop = try sites.getOrPut("Token");
        if (!gop.found_existing) gop.value_ptr.* = try std.ArrayList([]const u8).initCapacity(testing.allocator, 0);
        try gop.value_ptr.append(testing.allocator, mod);
    }
    emitter_helpers.host_type_decl_sites = &sites;
    defer emitter_helpers.host_type_decl_sites = null;

    var buffer: [256]u8 = undefined;
    var ce = emitter_helpers.CodeEmitter.init(&buffer);
    const field = ast.Field{ .name = "t", .type = "*Token" };
    try emitter_helpers.writeFieldType(&ce, field, null);
    try testing.expectEqualStrings("*Token", ce.getOutput());
}

test "proc dispatch needs a declared emitter and retains qualified identity" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var targets: emitter_helpers.ProcTargets = .{};
    try testing.expect(!targets.handlesZig("zig"));
    try targets.bind(alloc, "host", "\"emitter\": \"emit-zig\", \"primary\": true");
    try testing.expect(targets.isPrimary("host"));
    try testing.expect(!targets.isPrimary("host[optimized]"));
    try testing.expect(targets.handlesZig("host[optimized]"));
    try testing.expect(!targets.handlesZig("optimized"));
    try testing.expect(!targets.handlesZig("zig"));
    try testing.expectError(error.ConflictingTargetEmitter, targets.bind(alloc, "host", "\"emitter\": \"other\""));
    try testing.expectError(error.ConflictingPrimaryTarget, targets.bind(alloc, "second", "\"emitter\": \"emit-zig\", \"primary\": true"));
}

test "build choices stay scoped, idempotent and independent of handler identity" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const saved = emitter_helpers.proc_targets;
    defer emitter_helpers.proc_targets = saved;
    emitter_helpers.proc_targets = try emitter_helpers.ProcTargets.collect(alloc, &.{});
    const targets = &emitter_helpers.proc_targets;
    try targets.bind(alloc, "host", "\"emitter\":\"emit-zig\",\"primary\":true");
    try targets.bind(alloc, "native", "\"emitter\":\"emit-object\",\"command\":[\"driver\"]");
    try testing.expectError(error.ConflictingTargetEmitter, targets.bind(alloc, "native", "\"emitter\":\"emit-object\",\"command\":[\"other\"]"));
    var rows = emitter_helpers.VariantRows{ .rest = "\"app:run\": \"native[fast]\"," };
    const row = rows.next().?;
    try testing.expect(emitter_helpers.registerVariant(row.event_name, row.variant_name));
    try testing.expect(emitter_helpers.registerVariant(row.event_name, row.variant_name));
    try testing.expect(!emitter_helpers.registerVariant(row.event_name, "host"));
    try testing.expectEqualStrings("native[fast]", emitter_helpers.getVariant("app:run").?);
    try testing.expectEqualStrings("driver", targets.command(row.variant_name).?[0]);
    try testing.expect(targets.isPrimary("host"));
    try testing.expect(!targets.handlesZig(row.variant_name));
    try testing.expect(rows.next() == null);
    emitter_helpers.proc_targets = try emitter_helpers.ProcTargets.collect(alloc, &.{});
    try testing.expect(emitter_helpers.getVariant("app:run") == null);
}

test "entry object inputs retain absolute file identity without probing idle files" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var targets: emitter_helpers.ProcTargets = .{};
    try targets.bind(alloc, "native", "\"emitter\":\"emit-object\",\"command\":[\"python3\",\"./adapter.py\",\"mode\",\"./pkg/source.odin\"]");
    const command = targets.command("native").?;
    try testing.expectEqualStrings("python3", command[0]);
    const cwd = try std.process.getCwdAlloc(alloc);
    try testing.expectEqualStrings(try std.fs.path.join(alloc, &.{ cwd, "adapter.py" }), command[1]);
    try testing.expectEqualStrings("mode", command[2]);
    try testing.expectEqualStrings(try std.fs.path.join(alloc, &.{ cwd, "pkg", "source.odin" }), command[3]);
}

test "only non-linkable C companions are standalone facets" {
    var event = ast.EventDecl{
        .path = .{ .segments = &.{"pick"} },
        .input = .{ .fields = &.{} },
        .branches = &.{},
        .return_type = "*Tok",
    };
    var proc = ast.ProcDecl{
        .path = event.path,
        .body = .{ .text = "", .scope = .{ .bindings = &.{} } },
        .target = "c",
    };
    proc.location.file = "input.k";
    try testing.expect(!emitter_helpers.isStandaloneCFacet(&event, &proc));
    proc.location.file = "input.kc";
    try testing.expect(emitter_helpers.isStandaloneCFacet(&event, &proc));
    event.return_type = "i32";
    try testing.expect(!emitter_helpers.isStandaloneCFacet(&event, &proc));
    try testing.expectEqualStrings("int32_t", emitter_helpers.linkedCScalar(event.return_type.?).?);
}

test "allocator keeps the original alignment for every backing operation" {
    var buffer: [65536]u8 = undefined;
    var emitter = emitter_helpers.CodeEmitter.init(&buffer);
    try emitter_helpers.emitMainModuleStart(&emitter, false, false);
    const generated = emitter.getOutput();
    for ([_][]const u8{ "rawAlloc", "rawResize", "rawRemap", "rawFree" }) |operation| {
        const call = try std.fmt.allocPrint(testing.allocator, "__koruBacking(alignment).{s}(", .{operation});
        defer testing.allocator.free(call);
        try testing.expect(std.mem.indexOf(u8, generated, call) != null);
    }
}

test "private append requires fresh storage and a closed line arm" {
    const Proof = emitter_helpers.PrivateAppends;
    const Helpers = struct {
        fn site(name: []const []const u8, args: []const ast.Arg, children: []const ast.Continuation) ast.Continuation {
            return .{ .branch = "", .binding = null, .condition = null, .indent = 0, .continuations = children,
                .node = .{ .invocation = .{ .path = .{ .module_qualifier = "std.string", .segments = name },
                    .args = args } } };
        }
    };
    var append = Helpers.site(&.{"append"}, &.{ .{ .name = "s", .value = "buf" }, .{ .name = "text", .value = "l" } }, &.{});
    var take = Helpers.site(&.{"take"}, &.{.{ .name = "s", .value = "h" }}, (&append)[0..1]);
    take.branch = "ok";
    take.binding = "h";
    take.node.?.invocation.return_binding = "buf";
    var root = Helpers.site(&.{"from-page"}, &.{}, (&take)[0..1]);
    try testing.expect(Proof.analyze(&root).?.contains(&append.node.?.invocation));
    root.node.?.invocation.path.segments = &.{"new"};
    try testing.expect(Proof.analyze(&root) == null);
    root.node.?.invocation.path.segments = &.{"from-page"};
    var read = Helpers.site(&.{"len"}, &.{.{ .name = "s", .value = "buf" }}, (&append)[0..1]);
    take.continuations = (&read)[0..1];
    const projection = &read.node.?.invocation;
    try testing.expect(Proof.analyze(&root) == null);
    projection.sole_arg_stays_owned = true;
    try testing.expect(Proof.analyze(&root).?.contains(&append.node.?.invocation));
    var second = read;
    read.continuations = (&second)[0..1];
    try testing.expect(Proof.analyze(&root).?.contains(&append.node.?.invocation));
    second.node.?.invocation.sole_arg_stays_owned = false;
    try testing.expect(Proof.analyze(&root) == null);
    read.continuations = (&append)[0..1];
    projection.path.segments = &.{"publish"};
    try testing.expect(Proof.analyze(&root) == null);
    projection.path.segments = &.{"len"};
    projection.annotations = &.{"parallel"};
    try testing.expect(Proof.analyze(&root) == null);
    projection.annotations = &.{};
    projection.variant = "other";
    try testing.expect(Proof.analyze(&root) == null);
    projection.variant = null;
    projection.return_binding = "buf";
    try testing.expect(Proof.analyze(&root) == null);
    projection.return_binding = null;
    projection.args = &.{.{ .name = "s", .value = "other" }};
    try testing.expect(Proof.analyze(&root) == null);
    var lines = Helpers.site(&.{"read-lines"}, &.{.{ .name = "path", .value = "file" }}, (&append)[0..1]);
    lines.node.?.invocation.path.module_qualifier = "std.fs";
    take.continuations = (&lines)[0..1];
    append.kind = .effect;
    append.branch = "line";
    try testing.expect(Proof.analyze(&root) != null);
    append.node.?.invocation.annotations = &.{"parallel"};
    try testing.expect(Proof.analyze(&root) == null);
    append.node.?.invocation.annotations = &.{};
    append.node.?.invocation.args = &.{ .{ .name = "s", .value = "buf" }, .{ .name = "text", .value = "publish(buf)" } };
    try testing.expect(Proof.analyze(&root) == null);
    append.node.?.invocation.args = &.{ .{ .name = "s", .value = "buf" }, .{ .name = "text", .value = "l" } };
    const escape = Helpers.site(&.{"publish"}, &.{}, &.{});
    append.continuations = (&escape)[0..1];
    try testing.expect(Proof.analyze(&root) == null);
}

const SubflowTestHelpers = struct {
    fn field(name: []const u8, ty: []const u8) ast.Field {
        return .{ .name = name, .type = ty, .is_file = false, .is_embed_file = false, .is_source = false, .phantom = null, .expression = null, .expression_str = null, .owns_expression = false };
    }

    fn event(segs: []const []const u8, fields: []const ast.Field, branches: []const ast.Branch, ret: ?[]const u8) ast.EventDecl {
        return .{
            .path = .{ .segments = @constCast(segs) },
            .input = .{ .fields = fields },
            .branches = branches,
            .return_type = ret,
            .module = "input",
        };
    }

    fn invCont(branch: []const u8, binding: ?[]const u8, segs: []const []const u8, args: []const ast.Arg, ret_bind: ?[]const u8, children: []const ast.Continuation) ast.Continuation {
        return .{
            .branch = branch,
            .binding = binding,
            .condition = null,
            .indent = 0,
            .continuations = children,
            .node = .{ .invocation = .{
                .path = .{ .segments = @constCast(segs) },
                .args = args,
                .return_binding = ret_bind,
            } },
        };
    }

    fn leafCont(branch: []const u8, binding: ?[]const u8, node: ast.Node) ast.Continuation {
        return .{
            .branch = branch,
            .binding = binding,
            .condition = null,
            .indent = 0,
            .continuations = &.{},
            .node = node,
        };
    }

    fn emitSubflow(
        alloc: std.mem.Allocator,
        fixed_buf: ?[]u8,
        items: []const ast.Item,
        conts: []const ast.Continuation,
        via_ev: *const ast.EventDecl,
        source_name: []const u8,
        head_binding: ?[]const u8,
    ) ![]const u8 {
        var type_registry = type_registry_module.TypeRegistry.init(testing.allocator);
        defer type_registry.deinit();

        var emitter = if (fixed_buf) |buf|
            emitter_helpers.CodeEmitter.init(buf)
        else
            try emitter_helpers.CodeEmitter.initGrowable(alloc, 4096);

        try emitter_helpers.emitSubflowContinuations(
            &emitter,
            conts,
            0,
            "    ",
            items,
            null,
            &type_registry,
            "input",
            source_name,
            "main_module",
            true,
            via_ev,
            null,
            head_binding,
            items,
        );
        return if (fixed_buf != null) try alloc.dupe(u8, emitter.getOutput()) else emitter.getOutput();
    }
};

test "subflow void-step continuations lower nested record literal and field punning args" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const nested_fields = [_]ast.Field{
        SubflowTestHelpers.field("outer", "{ inner: { a: i64, b: i64 }, scale: i64 }"),
        SubflowTestHelpers.field("tag", "?i64"),
    };
    const sum_fields = [_]ast.Field{SubflowTestHelpers.field("env", "{ a: i64, b: i64 }")};
    const via_fields = [_]ast.Field{SubflowTestHelpers.field("my-scale", "i64")};
    const done_branches = [_]ast.Branch{
        .{ .name = "done", .payload = .{ .fields = &.{} }, .is_optional = false },
    };

    const via_ev = SubflowTestHelpers.event(&.{"via-void"}, &via_fields, &done_branches, "i64");
    const items = [_]ast.Item{
        .{ .event_decl = SubflowTestHelpers.event(&.{"sum-nested"}, &nested_fields, &done_branches, "i64") },
        .{ .event_decl = SubflowTestHelpers.event(&.{"sum"}, &sum_fields, &done_branches, "i64") },
        .{ .event_decl = via_ev },
    };

    const terminal_cont = [_]ast.Continuation{SubflowTestHelpers.leafCont("", null, .terminal)};
    const sum_args = [_]ast.Arg{.{ .name = "env", .value = "{ p.a, p.b }" }};
    const step_pun = [_]ast.Continuation{SubflowTestHelpers.invCont("", null, &.{"sum"}, &sum_args, "s", &terminal_cont)};
    const nested_args = [_]ast.Arg{.{ .name = "outer", .value = "{ inner: { a: p.a, b: 2 }, scale: my-scale }" }};
    const head_cont = [_]ast.Continuation{SubflowTestHelpers.invCont("", null, &.{"sum-nested"}, &nested_args, "r", &step_pun)};

    const output = try SubflowTestHelpers.emitSubflow(alloc, null, &items, &head_cont, &via_ev, "via_void", "p");
    try testing.expect(std.mem.indexOf(u8, output, ".outer = .{ .inner = .{ .a = __koru_adapt_produce(p.a), .b = 2 }, .scale = my_scale }, .tag = null") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".env = .{ .a = __koru_adapt_produce(p.a)") != null);
    try testing.expect(std.mem.indexOf(u8, output, ".b = __koru_adapt_produce(p.b) }") != null);
    try testing.expect(std.mem.indexOf(u8, output, "my-scale") == null);
}

test "subflow named-arm continuations lower record literals and array of records on return-switch and detached paths" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const sum_fields = [_]ast.Field{SubflowTestHelpers.field("env", "{ a: i64, b: i64 }")};
    const many_fields = [_]ast.Field{SubflowTestHelpers.field("envs", "[]const Env")};
    const n_fields = [_]ast.Field{SubflowTestHelpers.field("n", "i64")};
    const via_fields = [_]ast.Field{SubflowTestHelpers.field("my-scale", "i64")};
    const gate_branches = [_]ast.Branch{
        .{ .name = "yes", .payload = .{ .fields = &n_fields }, .is_optional = false },
        .{ .name = "no", .payload = .{ .fields = &n_fields }, .is_optional = false },
    };
    const done_branches = [_]ast.Branch{
        .{ .name = "done", .payload = .{ .fields = &.{} }, .is_optional = false },
    };

    const via_ev = SubflowTestHelpers.event(&.{"via-arm"}, &via_fields, &done_branches, "i64");
    const items = [_]ast.Item{
        .{ .event_decl = SubflowTestHelpers.event(&.{"sum"}, &sum_fields, &done_branches, "i64") },
        .{ .event_decl = SubflowTestHelpers.event(&.{"sum-many"}, &many_fields, &done_branches, "i64") },
        .{ .event_decl = SubflowTestHelpers.event(&.{"gate"}, &n_fields, &gate_branches, null) },
        .{ .event_decl = via_ev },
    };

    // Direct return-switch arm path with fixed-buffer indentDeeper coverage
    {
        var fixed_buf: [32768]u8 = undefined;
        const leaf = [_]ast.Continuation{SubflowTestHelpers.leafCont("", null, .terminal)};
        const args = [_]ast.Arg{.{ .name = "env", .value = "{ a: v, b: 2 }" }};
        const arms = [_]ast.Continuation{
            SubflowTestHelpers.invCont("yes", "v", &.{"sum"}, &args, "r", &leaf),
            SubflowTestHelpers.leafCont("no", "_", .terminal),
        };
        const fixed_out = try SubflowTestHelpers.emitSubflow(alloc, &fixed_buf, &items, &arms, &via_ev, "via_arm", null);
        try testing.expect(std.mem.indexOf(u8, fixed_out, ".env = .{ .a = __koru_adapt_produce(v), .b = 2 }") != null);
    }

    // Growable return-switch arm path with kebab subflow input escaping
    {
        const leaf = [_]ast.Continuation{SubflowTestHelpers.leafCont("", null, .terminal)};
        const args = [_]ast.Arg{.{ .name = "env", .value = "{ a: v, b: my-scale }" }};
        const arms = [_]ast.Continuation{
            SubflowTestHelpers.invCont("yes", "v", &.{"sum"}, &args, "r", &leaf),
            SubflowTestHelpers.leafCont("no", "_", .terminal),
        };
        const output = try SubflowTestHelpers.emitSubflow(alloc, null, &items, &arms, &via_ev, "via_arm", null);
        try testing.expect(std.mem.indexOf(u8, output, ".yes => |v|") != null);
        try testing.expect(std.mem.indexOf(u8, output, ".env = .{ .a = __koru_adapt_produce(v), .b = my_scale }") != null);
        try testing.expect(std.mem.indexOf(u8, output, "my-scale") == null);
    }

    // Detached continuation-body path (.expression leaf triggers detachedEmissionContext)
    {
        const leaf = [_]ast.Continuation{SubflowTestHelpers.leafCont("", null, .{ .expression = "r" })};
        const args = [_]ast.Arg{.{ .name = "envs", .value = "[{ a: v, b: 2 }, { a: 3, b: my-scale }]" }};
        const arms = [_]ast.Continuation{
            SubflowTestHelpers.invCont("yes", "v", &.{"sum-many"}, &args, "r", &leaf),
            SubflowTestHelpers.leafCont("no", "_", .{ .expression = "0" }),
        };
        const output = try SubflowTestHelpers.emitSubflow(alloc, null, &items, &arms, &via_ev, "via_arm", null);
        try testing.expect(std.mem.indexOf(u8, output, ".envs = &[_]Env{ .{ .a = __koru_adapt_produce(v), .b = 2 }, .{ .a = 3, .b = my_scale } }") != null or
            std.mem.indexOf(u8, output, ".envs = &[_]Env{ .{ .a = v, .b = 2 }, .{ .a = 3, .b = my_scale } }") != null);
        try testing.expect(std.mem.indexOf(u8, output, "my-scale") == null);
    }
}

