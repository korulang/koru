const std = @import("std");

const Checkout = struct {
    revision: ?[]const u8 = null,
    dirty: ?bool = null,
};

fn checkoutAtBuild(b: *std.Build) Checkout {
    // An archive unpacked inside another repo must not inherit its identity.
    b.build_root.handle.access(".git", .{}) catch return .{};
    const result = std.process.Child.run(.{
        .allocator = b.allocator,
        .cwd = b.pathFromRoot("."),
        .argv = &.{ "git", "--no-optional-locks", "status", "--porcelain=v2", "--branch", "--no-ahead-behind", "--untracked-files=normal" },
    }) catch return .{};
    if (result.term != .Exited or result.term.Exited != 0) return .{};

    var lines = std.mem.tokenizeAny(u8, result.stdout, "\r\n");
    const prefix = "# branch.oid ";
    const first = lines.next() orelse return .{};
    if (!std.mem.startsWith(u8, first, prefix)) return .{};
    const oid = first[prefix.len..];
    if (std.mem.eql(u8, oid, "(initial)")) return .{};
    while (lines.next()) |line| {
        if (line[0] != '#') return .{ .revision = oid, .dirty = true };
    }
    return .{ .revision = oid, .dirty = false };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Create shared modules
    const ast_module = b.createModule(.{
        .root_source_file = b.path("src/ast.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lexer_module = b.createModule(.{
        .root_source_file = b.path("src/lexer.zig"),
        .target = target,
        .optimize = optimize,
    });

    const errors_module = b.createModule(.{
        .root_source_file = b.path("src/errors.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Log module for compiler verbosity control
    const log_module = b.createModule(.{
        .root_source_file = b.path("src/log.zig"),
        .target = target,
        .optimize = optimize,
    });
    // Config module for koru.json parsing
    const config_module = b.createModule(.{
        .root_source_file = b.path("src/config.zig"),
        .target = target,
        .optimize = optimize,
    });
    config_module.addImport("log", log_module);

    // File types module: canonical Koru extension list + helpers
    const file_types_module = b.createModule(.{
        .root_source_file = b.path("src/file_types.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Module resolver for import path resolution
    const module_resolver_module = b.createModule(.{
        .root_source_file = b.path("src/module_resolver.zig"),
        .target = target,
        .optimize = optimize,
    });
    module_resolver_module.addImport("config", config_module);
    module_resolver_module.addImport("log", log_module);
    module_resolver_module.addImport("file_types", file_types_module);

    // AST depends on errors for SourceLocation
    ast_module.addImport("errors", errors_module);

    // Type registry module (needed by parser and others)
    const type_registry_module = b.createModule(.{
        .root_source_file = b.path("src/type_registry.zig"),
        .target = target,
        .optimize = optimize,
    });
    type_registry_module.addImport("ast", ast_module);
    type_registry_module.addImport("log", log_module);

    // Keyword registry module for [keyword] annotation resolution
    const keyword_registry_module = b.createModule(.{
        .root_source_file = b.path("src/keyword_registry.zig"),
        .target = target,
        .optimize = optimize,
    });
    keyword_registry_module.addImport("ast", ast_module);
    keyword_registry_module.addImport("log", log_module);

    // Parser module with dependencies
    // Parse-time name normalizer (kebab -> snake). Shares ast_module so its
    // ast.* types are identical to the parser's (avoids module-identity mismatch).
    const ast_mangle_module = b.createModule(.{
        .root_source_file = b.path("src/ast_mangle.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_mangle_module.addImport("ast", ast_module);

    const parser_module = b.createModule(.{
        .root_source_file = b.path("src/parser.zig"),
        .target = target,
        .optimize = optimize,
    });
    parser_module.addImport("ast", ast_module);
    parser_module.addImport("ast_mangle", ast_mangle_module);
    parser_module.addImport("lexer", lexer_module);
    parser_module.addImport("errors", errors_module);
    parser_module.addImport("type_registry", type_registry_module);
    parser_module.addImport("module_resolver", module_resolver_module);
    parser_module.addImport("log", log_module);
    parser_module.addImport("file_types", file_types_module);

    // Expression parser module
    const expression_parser_module = b.createModule(.{
        .root_source_file = b.path("src/expression_parser.zig"),
        .target = target,
        .optimize = optimize,
    });
    expression_parser_module.addImport("lexer", lexer_module);
    expression_parser_module.addImport("ast", ast_module);

    // Comptime evaluator module — the comptime Koru interpreter core
    const comptime_eval_module = b.createModule(.{
        .root_source_file = b.path("src/comptime_eval.zig"),
        .target = target,
        .optimize = optimize,
    });
    comptime_eval_module.addImport("ast", ast_module);
    comptime_eval_module.addImport("expression_parser", expression_parser_module);
    // parser evaluates annotation entries (the import gate) through the one evaluator
    parser_module.addImport("comptime_eval", comptime_eval_module);

    // Expression code generator module
    const expression_codegen_module = b.createModule(.{
        .root_source_file = b.path("src/expression_codegen.zig"),
        .target = target,
        .optimize = optimize,
    });
    expression_codegen_module.addImport("ast", ast_module);

    // Site hash — fuzzy hierarchical program addresses (module→item→site→detail)
    const site_hash_module = b.createModule(.{
        .root_source_file = b.path("src/site_hash.zig"),
        .target = target,
        .optimize = optimize,
    });
    site_hash_module.addImport("ast", ast_module);
    site_hash_module.addImport("errors", errors_module);

    // Union collector module for inline flows
    const union_collector_module = b.createModule(.{
        .root_source_file = b.path("src/union_collector.zig"),
        .target = target,
        .optimize = optimize,
    });
    union_collector_module.addImport("ast", ast_module);

    // Codegen utilities module (Zig keyword escaping, etc.)
    const codegen_utils_module = b.createModule(.{
        .root_source_file = b.path("src/codegen_utils.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Union codegen module for inline flows
    const union_codegen_module = b.createModule(.{
        .root_source_file = b.path("src/union_codegen.zig"),
        .target = target,
        .optimize = optimize,
    });
    union_codegen_module.addImport("ast", ast_module);
    union_codegen_module.addImport("expression_codegen", expression_codegen_module);
    union_codegen_module.addImport("codegen_utils", codegen_utils_module);

    // Add expression parser and union modules to parser module
    parser_module.addImport("expression_parser", expression_parser_module);
    parser_module.addImport("union_collector", union_collector_module);
    parser_module.addImport("union_codegen", union_codegen_module);

    // Phantom parser library module
    const phantom_parser_module = b.createModule(.{
        .root_source_file = b.path("koru_std/phantom_parser.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Branch checker module
    const branch_checker_module = b.createModule(.{
        .root_source_file = b.path("src/branch_checker.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Shape checker module with dependencies
    const shape_checker_module = b.createModule(.{
        .root_source_file = b.path("src/shape_checker.zig"),
        .target = target,
        .optimize = optimize,
    });
    shape_checker_module.addImport("ast", ast_module);
    shape_checker_module.addImport("errors", errors_module);
    shape_checker_module.addImport("phantom_parser", phantom_parser_module);
    shape_checker_module.addImport("branch_checker", branch_checker_module);
    shape_checker_module.addImport("log", log_module);
    shape_checker_module.addImport("type_registry", type_registry_module);

    // Flow checker module
    const flow_checker_module = b.createModule(.{
        .root_source_file = b.path("src/flow_checker.zig"),
        .target = target,
        .optimize = optimize,
    });
    flow_checker_module.addImport("ast", ast_module);
    flow_checker_module.addImport("errors", errors_module);
    flow_checker_module.addImport("branch_checker", branch_checker_module);
    flow_checker_module.addImport("expression_parser", expression_parser_module);
    flow_checker_module.addImport("phantom_parser", phantom_parser_module);

    // Phantom semantic checker module
    const phantom_semantic_checker_module = b.createModule(.{
        .root_source_file = b.path("src/phantom_semantic_checker.zig"),
        .target = target,
        .optimize = optimize,
    });
    phantom_semantic_checker_module.addImport("ast", ast_module);
    phantom_semantic_checker_module.addImport("errors", errors_module);
    phantom_semantic_checker_module.addImport("phantom_parser", phantom_parser_module);
    phantom_semantic_checker_module.addImport("log", log_module);

    // Type context module (moved here to avoid duplicate definition)
    const type_context_module = b.createModule(.{
        .root_source_file = b.path("src/type_context.zig"),
        .target = target,
        .optimize = optimize,
    });
    type_context_module.addImport("ast", ast_module);
    type_context_module.addImport("type_registry", type_registry_module);

    // Type inference module with dependencies (defined first as it's used by others)
    const type_inference_module = b.createModule(.{
        .root_source_file = b.path("src/type_inference.zig"),
        .target = target,
        .optimize = optimize,
    });
    type_inference_module.addImport("ast", ast_module);
    type_inference_module.addImport("errors", errors_module);

    // Update shape checker to include type inference
    shape_checker_module.addImport("type_inference", type_inference_module);

    // Tap collector module for Event Taps
    const tap_collector_module = b.createModule(.{
        .root_source_file = b.path("src/tap_collector.zig"),
        .target = target,
        .optimize = optimize,
    });
    tap_collector_module.addImport("ast", ast_module);
    tap_collector_module.addImport("log", log_module);

    // Tap codegen module for Event Tap code generation
    const tap_codegen_module = b.createModule(.{
        .root_source_file = b.path("src/tap_codegen.zig"),
        .target = target,
        .optimize = optimize,
    });
    tap_codegen_module.addImport("ast", ast_module);
    tap_codegen_module.addImport("expression_codegen", expression_codegen_module);

    // Compiler requires collector module for ~compiler:requires AST walking
    const compiler_requires_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_requires.zig"),
        .target = target,
        .optimize = optimize,
    });
    compiler_requires_module.addImport("ast", ast_module);
    compiler_requires_module.addImport("log", log_module);

    // Package requirements collector module for ~std.package:requires.* AST walking
    const package_requires_module = b.createModule(.{
        .root_source_file = b.path("src/package_requires.zig"),
        .target = target,
        .optimize = optimize,
    });
    package_requires_module.addImport("ast", ast_module);

    // Build.zig generation library for build_backend.zig
    const emit_build_zig_module = b.createModule(.{
        .root_source_file = b.path("src/emit_build_zig.zig"),
        .target = target,
        .optimize = optimize,
    });
    emit_build_zig_module.addImport("log", log_module);

    // .app packaging for `koru bundle`
    const app_bundle_module = b.createModule(.{
        .root_source_file = b.path("src/app_bundle.zig"),
        .target = target,
        .optimize = optimize,
    });
    app_bundle_module.addImport("emit_build_zig", emit_build_zig_module);
    app_bundle_module.addImport("compiler_requires", compiler_requires_module);

    // Package file generation library for package.json, Cargo.toml, etc.
    const emit_package_files_module = b.createModule(.{
        .root_source_file = b.path("src/emit_package_files.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Shape analyzer module with dependencies
    const shape_analyzer_module = b.createModule(.{
        .root_source_file = b.path("src/shape_analyzer.zig"),
        .target = target,
        .optimize = optimize,
    });
    shape_analyzer_module.addImport("ast", ast_module);
    shape_analyzer_module.addImport("errors", errors_module);
    shape_analyzer_module.addImport("type_inference", type_inference_module);
    shape_analyzer_module.addImport("type_registry", type_registry_module);
    shape_analyzer_module.addImport("type_context", type_context_module);
    shape_analyzer_module.addImport("log", log_module);

    // Note: Old emitter.zig removed - we use ast_serializer now for metacircular compilation

    // AST Transformation module (moved up for main exe)
    const ast_transform_module = b.createModule(.{
        .root_source_file = b.path("src/ast_transform.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_transform_module.addImport("ast", ast_module);
    ast_transform_module.addImport("errors", errors_module);

    const recurrence_collapse_module = b.createModule(.{
        .root_source_file = b.path("src/recurrence_collapse.zig"),
        .target = target,
        .optimize = optimize,
    });
    recurrence_collapse_module.addImport("ast", ast_module);
    recurrence_collapse_module.addImport("errors", errors_module);

    // AST Visitor module (moved up for main exe)
    const ast_visitor_module = b.createModule(.{
        .root_source_file = b.path("src/ast_visitor.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_visitor_module.addImport("ast", ast_module);
    ast_visitor_module.addImport("ast_transform", ast_transform_module);

    // Inline transformation module (moved up for main exe)
    const inline_transform_module = b.createModule(.{
        .root_source_file = b.path("src/transforms/inline_small_events.zig"),
        .target = target,
        .optimize = optimize,
    });
    inline_transform_module.addImport("ast", ast_module);
    inline_transform_module.addImport("ast_transform", ast_transform_module);
    inline_transform_module.addImport("ast_visitor", ast_visitor_module);

    // AST Serializer module for Phase 2
    const ast_serializer_module = b.createModule(.{
        .root_source_file = b.path("src/ast_serializer.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_serializer_module.addImport("ast", ast_module);
    ast_serializer_module.addImport("parser", parser_module);
    ast_serializer_module.addImport("log", log_module);

    // AST ⇄ JSON reflective round-trip (replaces serialize-into-Zig-source).
    const ast_json_module = b.createModule(.{
        .root_source_file = b.path("src/ast_json.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_json_module.addImport("ast", ast_module);
    ast_json_module.addImport("parser", parser_module);

    // Canonical printer: post-parse AST → canonical Koru source (`koruc --print`).
    const ast_printer_module = b.createModule(.{
        .root_source_file = b.path("src/ast_printer.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_printer_module.addImport("ast", ast_module);
    ast_printer_module.addImport("parser", parser_module);
    ast_printer_module.addImport("ast_json", ast_json_module);

    // Compiler Config module - feature flags and configuration
    const compiler_config_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_config.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Emitter Helpers module - extracted helper functions for visitor pattern
    const emitter_helpers_module = b.createModule(.{
        .root_source_file = b.path("src/emitter_helpers.zig"),
        .target = target,
        .optimize = optimize,
    });
    emitter_helpers_module.addImport("ast", ast_module);
    emitter_helpers_module.addImport("errors", errors_module);
    emitter_helpers_module.addImport("compiler_config", compiler_config_module);
    emitter_helpers_module.addImport("type_registry", type_registry_module);
    emitter_helpers_module.addImport("codegen_utils", codegen_utils_module);
    emitter_helpers_module.addImport("log", log_module);

    // Old emitter.zig DELETED - using visitor_emitter now

    // Annotation Parser module - parses and queries parametrized annotations
    const annotation_parser_module = b.createModule(.{
        .root_source_file = b.path("src/annotation_parser.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Add annotation_parser to flow_checker (defined earlier, but needs this dep)
    flow_checker_module.addImport("annotation_parser", annotation_parser_module);
    // parser (defined earlier) delimits annotation-block entries through it
    parser_module.addImport("annotation_parser", annotation_parser_module);
    flow_checker_module.addImport("log", log_module);
    // emitter_helpers (defined earlier) detects `~[transform]proc` implementations
    emitter_helpers_module.addImport("annotation_parser", annotation_parser_module);
    keyword_registry_module.addImport("annotation_parser", annotation_parser_module);

    // Visitor Emitter module - visitor-based orchestration
    const visitor_emitter_module = b.createModule(.{
        .root_source_file = b.path("src/visitor_emitter.zig"),
        .target = target,
        .optimize = optimize,
    });
    visitor_emitter_module.addImport("ast", ast_module);
    visitor_emitter_module.addImport("emitter_helpers", emitter_helpers_module);
    visitor_emitter_module.addImport("ast_visitor", ast_visitor_module);
    visitor_emitter_module.addImport("type_registry", type_registry_module);
    visitor_emitter_module.addImport("annotation_parser", annotation_parser_module);
    visitor_emitter_module.addImport("codegen_utils", codegen_utils_module);
    visitor_emitter_module.addImport("log", log_module);
    visitor_emitter_module.addImport("file_types", file_types_module);
    visitor_emitter_module.addImport("comptime_eval", comptime_eval_module);

    // Tap Pattern Matcher module - pattern matching for tap registration
    const glob_pattern_matcher_module = b.createModule(.{
        .root_source_file = b.path("src/glob_pattern_matcher.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_module.addImport("glob_pattern_matcher", glob_pattern_matcher_module);
    shape_checker_module.addImport("glob_pattern_matcher", glob_pattern_matcher_module);

    // Tap Registry module - backend pass for event tap collection
    const tap_registry_module = b.createModule(.{
        .root_source_file = b.path("src/tap_registry.zig"),
        .target = target,
        .optimize = optimize,
    });
    tap_registry_module.addImport("ast", ast_module);
    tap_registry_module.addImport("errors", errors_module);
    tap_registry_module.addImport("glob_pattern_matcher", glob_pattern_matcher_module);
    tap_registry_module.addImport("log", log_module);

    // Runtime Registry module - backend pass for runtime scope collection
    const runtime_registry_module = b.createModule(.{
        .root_source_file = b.path("src/runtime_registry.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Canonicalize Names module - Qualify all DottedPaths after import resolution
    const canonicalize_names_module = b.createModule(.{
        .root_source_file = b.path("src/canonicalize_names.zig"),
        .target = target,
        .optimize = optimize,
    });
    canonicalize_names_module.addImport("ast", ast_module);
    canonicalize_names_module.addImport("log", log_module);
    canonicalize_names_module.addImport("module_resolver", module_resolver_module);

    // Host-type scope checker - refuse bare cross-module host-type references
    // (220_031, ruled 2026-09-06): bare is module-local; cross-module is `*mod:Type`.
    const host_type_scope_checker_module = b.createModule(.{
        .root_source_file = b.path("src/host_type_scope_checker.zig"),
        .target = target,
        .optimize = optimize,
    });
    host_type_scope_checker_module.addImport("ast", ast_module);
    host_type_scope_checker_module.addImport("errors", errors_module);
    host_type_scope_checker_module.addImport("type_registry", type_registry_module);

    // Meta Events module - Inject koru:start and koru:end lifecycle events into AST
    const meta_events_module = b.createModule(.{
        .root_source_file = b.path("src/meta_events.zig"),
        .target = target,
        .optimize = optimize,
    });
    meta_events_module.addImport("ast", ast_module);
    meta_events_module.addImport("errors", errors_module);

    // Validate Abstract Implementation module
    const validate_abstract_impl_module = b.createModule(.{
        .root_source_file = b.path("src/validate_abstract_impl.zig"),
        .target = target,
        .optimize = optimize,
    });
    validate_abstract_impl_module.addImport("ast", ast_module);
    validate_abstract_impl_module.addImport("errors", errors_module);
    validate_abstract_impl_module.addImport("log", log_module);

    // Validate Contract/Implementation file split module (Phase 3, KORU111)
    const validate_contract_impl_module = b.createModule(.{
        .root_source_file = b.path("src/validate_contract_impl.zig"),
        .target = target,
        .optimize = optimize,
    });
    validate_contract_impl_module.addImport("ast", ast_module);
    validate_contract_impl_module.addImport("errors", errors_module);
    validate_contract_impl_module.addImport("file_types", file_types_module);

    // Resolve Abstract/Impl module - renames defaults to .default when overrides exist
    const resolve_abstract_impl_module = b.createModule(.{
        .root_source_file = b.path("src/resolve_abstract_impl.zig"),
        .target = target,
        .optimize = optimize,
    });
    resolve_abstract_impl_module.addImport("ast", ast_module);

    // Lightweight flow parser for interpreter eval (no type_registry, module_resolver, etc.)
    const flow_parser_module = b.createModule(.{
        .root_source_file = b.path("src/flow_parser.zig"),
        .target = target,
        .optimize = optimize,
    });
    flow_parser_module.addImport("ast", ast_module);
    flow_parser_module.addImport("lexer", lexer_module);
    flow_parser_module.addImport("errors", errors_module);
    flow_parser_module.addImport("expression_parser", expression_parser_module);

    // Tap Transformer module - AST transformation pass for zero-cost taps
    const tap_transformer_module = b.createModule(.{
        .root_source_file = b.path("src/tap_transformer.zig"),
        .target = target,
        .optimize = optimize,
    });
    tap_transformer_module.addImport("ast", ast_module);
    tap_transformer_module.addImport("tap_registry", tap_registry_module);
    tap_transformer_module.addImport("emitter_helpers", emitter_helpers_module);
    tap_transformer_module.addImport("log", log_module);
    // NOTE: purity_helpers dependency added later after module is defined

    // Now add tap_registry to modules that need it
    emitter_helpers_module.addImport("tap_registry", tap_registry_module);
    visitor_emitter_module.addImport("tap_registry", tap_registry_module);

    // Main compiler executable
    const exe = b.addExecutable(.{
        .name = "koruc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const checkout = checkoutAtBuild(b);
    const build_info = b.addOptions();
    build_info.addOption(?[]const u8, "revision", checkout.revision);
    build_info.addOption(?bool, "dirty", checkout.dirty);
    exe.root_module.addOptions("build_info", build_info);

    // Add module imports to koruc
    exe.root_module.addImport("parser", parser_module);
    exe.root_module.addImport("lexer", lexer_module);
    exe.root_module.addImport("log", log_module);
    exe.root_module.addImport("shape_checker", shape_checker_module);
    exe.root_module.addImport("phantom_semantic_checker", phantom_semantic_checker_module);
    exe.root_module.addImport("tap_collector", tap_collector_module);
    exe.root_module.addImport("tap_codegen", tap_codegen_module);
    exe.root_module.addImport("compiler_requires", compiler_requires_module);
    exe.root_module.addImport("package_requires", package_requires_module);
    exe.root_module.addImport("emit_build_zig", emit_build_zig_module);
    exe.root_module.addImport("app_bundle", app_bundle_module);
    exe.root_module.addImport("emit_package_files", emit_package_files_module);
    exe.root_module.addImport("config", config_module);
    exe.root_module.addImport("module_resolver", module_resolver_module);
    exe.root_module.addImport("file_types", file_types_module);
    exe.root_module.addImport("annotation_parser", annotation_parser_module);
    // emitter module removed - using visitor_emitter
    exe.root_module.addImport("ast", ast_module);
    exe.root_module.addImport("errors", errors_module);
    exe.root_module.addImport("site_hash", site_hash_module);
    exe.root_module.addImport("type_registry", type_registry_module);
    exe.root_module.addImport("keyword_registry", keyword_registry_module);
    exe.root_module.addImport("ast_serializer", ast_serializer_module);
    exe.root_module.addImport("ast_json", ast_json_module);
    exe.root_module.addImport("ast_printer", ast_printer_module);
    exe.root_module.addImport("ast_transform", ast_transform_module);
    exe.root_module.addImport("recurrence_collapse", recurrence_collapse_module);
    exe.root_module.addImport("transforms/inline_small_events", inline_transform_module);

    // Add visitor emitter modules (needed for generateComptimeBackendEmitted)
    exe.root_module.addImport("compiler_config", compiler_config_module);
    exe.root_module.addImport("emitter_helpers", emitter_helpers_module);
    exe.root_module.addImport("visitor_emitter", visitor_emitter_module);
    exe.root_module.addImport("tap_registry", tap_registry_module);
    exe.root_module.addImport("runtime_registry", runtime_registry_module);
    exe.root_module.addImport("tap_transformer", tap_transformer_module);
    exe.root_module.addImport("canonicalize_names", canonicalize_names_module);
    exe.root_module.addImport("host_type_scope_checker", host_type_scope_checker_module);
    exe.root_module.addImport("meta_events", meta_events_module);
    exe.root_module.addImport("validate_abstract_impl", validate_abstract_impl_module);
    exe.root_module.addImport("validate_contract_impl", validate_contract_impl_module);
    exe.root_module.addImport("resolve_abstract_impl", resolve_abstract_impl_module);
    exe.root_module.addImport("flow_parser", flow_parser_module);
    exe.root_module.addImport("comptime_eval", comptime_eval_module);
    exe.root_module.addImport("flow_checker", flow_checker_module);
    exe.root_module.addImport("branch_checker", branch_checker_module);
    exe.root_module.addImport("codegen_utils", codegen_utils_module);

    // Functional AST modules
    const ast_functional_module = b.createModule(.{
        .root_source_file = b.path("src/ast_functional.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_functional_module.addImport("ast", ast_module);

    const transform_functional_module = b.createModule(.{
        .root_source_file = b.path("src/transform_functional.zig"),
        .target = target,
        .optimize = optimize,
    });
    transform_functional_module.addImport("ast", ast_module);
    phantom_semantic_checker_module.addImport("ast_functional", ast_functional_module);
    transform_functional_module.addImport("ast_functional", ast_functional_module);

    const inline_functional_module = b.createModule(.{
        .root_source_file = b.path("src/transforms/inline_small_events_functional.zig"),
        .target = target,
        .optimize = optimize,
    });
    inline_functional_module.addImport("ast", ast_module);
    inline_functional_module.addImport("ast_functional", ast_functional_module);
    inline_functional_module.addImport("transform_functional", transform_functional_module);

    exe.root_module.addImport("ast_functional", ast_functional_module);
    exe.root_module.addImport("transform_functional", transform_functional_module);
    exe.root_module.addImport("transforms/inline_small_events_functional", inline_functional_module);

    // Auto-dispose inserter module
    const auto_discharge_inserter_module = b.createModule(.{
        .root_source_file = b.path("src/auto_discharge_inserter.zig"),
        .target = target,
        .optimize = optimize,
    });
    auto_discharge_inserter_module.addImport("ast", ast_module);
    auto_discharge_inserter_module.addImport("ast_functional", ast_functional_module);
    auto_discharge_inserter_module.addImport("errors", errors_module);
    auto_discharge_inserter_module.addImport("phantom_parser", phantom_parser_module);
    auto_discharge_inserter_module.addImport("log", log_module);
    auto_discharge_inserter_module.addImport("annotation_parser", annotation_parser_module);
    exe.root_module.addImport("auto_discharge_inserter", auto_discharge_inserter_module);

    // Dead Strip pass module
    const dead_strip_module = b.createModule(.{
        .root_source_file = b.path("src/dead_strip.zig"),
        .target = target,
        .optimize = optimize,
    });
    dead_strip_module.addImport("ast", ast_module);
    exe.root_module.addImport("dead_strip", dead_strip_module);

    // Transform Collector module for two-layer AST transformation
    const transform_collector_module = b.createModule(.{
        .root_source_file = b.path("src/transform_collector.zig"),
        .target = target,
        .optimize = optimize,
    });
    transform_collector_module.addImport("ast", ast_module);
    transform_collector_module.addImport("ast_functional", ast_functional_module);
    exe.root_module.addImport("transform_collector", transform_collector_module);

    // Template utils module for template expansion
    const template_utils_module = b.createModule(.{
        .root_source_file = b.path("src/template_utils.zig"),
        .target = target,
        .optimize = optimize,
    });
    template_utils_module.addImport("ast", ast_module);
    exe.root_module.addImport("template_utils", template_utils_module);

    // Liquid template engine
    const liquid_module = b.createModule(.{
        .root_source_file = b.path("src/liquid.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("liquid", liquid_module);

    // JSON → liquid record tree. One entry in the parser palette; produces the
    // walkable `record` nodes the template engine consumes (docs/PARSER_PALETTE.md).
    const json_parser_module = b.createModule(.{
        .root_source_file = b.path("src/json_parser.zig"),
        .target = target,
        .optimize = optimize,
    });
    json_parser_module.addImport("liquid", liquid_module);
    exe.root_module.addImport("json_parser", json_parser_module);

    // Koru struct-literal → liquid record tree. Parser-palette entry feeding the
    // capture rework: `captured({...})` lowers via this record (docs/PARSER_PALETTE.md).
    const struct_literal_module = b.createModule(.{
        .root_source_file = b.path("src/struct_literal.zig"),
        .target = target,
        .optimize = optimize,
    });
    struct_literal_module.addImport("liquid", liquid_module);
    exe.root_module.addImport("struct_literal", struct_literal_module);

    // Canonical type identity (module graph + declared-type scope + TypeId)
    const type_identity_module = b.createModule(.{
        .root_source_file = b.path("src/type_identity.zig"),
        .target = target,
        .optimize = optimize,
    });
    type_identity_module.addImport("ast", ast_module);
    type_identity_module.addImport("phantom_parser", phantom_parser_module);
    type_identity_module.addImport("struct_literal", struct_literal_module);
    exe.root_module.addImport("type_identity", type_identity_module);
    phantom_semantic_checker_module.addImport("type_identity", type_identity_module);
    ast_transform_module.addImport("type_identity", type_identity_module);
    auto_discharge_inserter_module.addImport("type_identity", type_identity_module);
    host_type_scope_checker_module.addImport("type_identity", type_identity_module);
    // canonicalize_names rewrites `Ident[params]` → `Ident_params` in type
    // strings; the type-vs-annotation discriminator lives in struct_literal.
    canonicalize_names_module.addImport("struct_literal", struct_literal_module);
    // Shared record-classification predicates: the parser classifies `-> {...}`
    // produce bodies and the emitter lowers records, both from this one module.
    parser_module.addImport("struct_literal", struct_literal_module);
    emitter_helpers_module.addImport("struct_literal", struct_literal_module);
    // flow_checker reads field defaults back out of record return-type text —
    // the same field splitter parseShape uses.
    flow_checker_module.addImport("struct_literal", struct_literal_module);
    // The emitter's signature-type scan decomposes `{...}` return/field types
    // with the same field list parser.
    visitor_emitter_module.addImport("struct_literal", struct_literal_module);

    // Template processor: walks AST, renders `[template]` proc bodies
    // through Liquid.
    const template_processor_module = b.createModule(.{
        .root_source_file = b.path("src/template_processor.zig"),
        .target = target,
        .optimize = optimize,
    });
    template_processor_module.addImport("ast", ast_module);
    template_processor_module.addImport("liquid", liquid_module);
    template_processor_module.addImport("log", log_module);
    template_processor_module.addImport("struct_literal", struct_literal_module);
    template_processor_module.addImport("codegen_utils", codegen_utils_module);
    exe.root_module.addImport("template_processor", template_processor_module);
    // The discharge inserter re-renders a template invocation's inline_body
    // when it mutates that invocation's arm list (optional-arm padding,
    // anonymous-arm resolution) — stale `.continue` markers otherwise name
    // the arm list as it was at elaborate time.
    auto_discharge_inserter_module.addImport("template_processor", template_processor_module);

    // Transform Pass Runner module - generic AST walker for transforms
    const transform_pass_runner_module = b.createModule(.{
        .root_source_file = b.path("src/transform_pass_runner.zig"),
        .target = target,
        .optimize = optimize,
    });
    transform_pass_runner_module.addImport("ast", ast_module);
    transform_pass_runner_module.addImport("ast_functional", ast_functional_module);
    transform_pass_runner_module.addImport("annotation_parser", annotation_parser_module);
    transform_pass_runner_module.addImport("template_utils", template_utils_module);
    transform_pass_runner_module.addImport("liquid", liquid_module);
    transform_pass_runner_module.addImport("log", log_module);
    transform_pass_runner_module.addImport("glob_pattern_matcher", glob_pattern_matcher_module);
    exe.root_module.addImport("transform_pass_runner", transform_pass_runner_module);

    // NOTE: compiler.zig (CompilerBootstrap) removed - abstract/impl handles coordinate overrides

    b.installArtifact(exe);

    // Create a run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the compiler");
    run_step.dependOn(&run_cmd.step);

    // Tests - simpler approach

    // Compiler Coordinator module for multi-pass optimization
    const coordinator_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_coordinator.zig"),
        .target = target,
        .optimize = optimize,
    });
    coordinator_module.addImport("ast", ast_module);
    coordinator_module.addImport("ast_transform", ast_transform_module);
    coordinator_module.addImport("ast_visitor", ast_visitor_module);
    coordinator_module.addImport("transforms/inline_small_events.zig", inline_transform_module);

    const parser_tests = b.addTest(.{
        .name = "parser_tests",
        .root_module = parser_module,
    });

    const ast_serializer_tests = b.addTest(.{
        .name = "ast_serializer_tests",
        .root_module = ast_serializer_module,
    });

    const ast_json_tests = b.addTest(.{
        .name = "ast_json_tests",
        .root_module = ast_json_module,
    });

    // The diagnostic sink lives here, and its test is the only thing standing
    // between us and a fifth hand-rolled copy of it.
    const errors_tests = b.addTest(.{
        .name = "errors_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/errors.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const lexer_tests = b.addTest(.{
        .name = "lexer_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/lexer.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const shape_checker_tests = b.addTest(.{
        .name = "shape_checker_tests",
        .root_module = shape_checker_module,
    });

    // codegen_utils tests — the shared expression lowering, including the
    // span-tracking operator rewrite that conditions, guards and body values
    // all pass through. `std`-only, so it needs no module wiring.
    const codegen_utils_tests = b.addTest(.{
        .name = "codegen_utils_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/codegen_utils.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const tap_collector_tests = b.addTest(.{
        .name = "tap_collector_tests",
        .root_module = tap_collector_module,
    });

    const tap_codegen_tests = b.addTest(.{
        .name = "tap_codegen_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/tap_codegen_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    tap_codegen_tests.root_module.addImport("tap_codegen", tap_codegen_module);
    tap_codegen_tests.root_module.addImport("ast", ast_module);
    tap_codegen_tests.root_module.addImport("expression_codegen", expression_codegen_module);

    // Visitor Emitter tests - orchestration tests
    const visitor_emitter_tests = b.addTest(.{
        .name = "visitor_emitter_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/visitor_emitter_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    visitor_emitter_tests.root_module.addImport("ast", ast_module);
    visitor_emitter_tests.root_module.addImport("emitter_helpers", emitter_helpers_module);
    visitor_emitter_tests.root_module.addImport("visitor_emitter", visitor_emitter_module);
    visitor_emitter_tests.root_module.addImport("tap_registry", tap_registry_module);
    visitor_emitter_tests.root_module.addImport("type_registry", type_registry_module);
    visitor_emitter_tests.root_module.addImport("log", log_module);
    visitor_emitter_tests.root_module.addImport("annotation_parser", annotation_parser_module);
    visitor_emitter_tests.root_module.addImport("codegen_utils", codegen_utils_module);
    visitor_emitter_tests.root_module.addImport("file_types", file_types_module);

    const integration_tests = b.addTest(.{
        .name = "integration_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/parser_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // Need to add dependencies for the integration test
    integration_tests.root_module.addImport("parser", parser_module);
    integration_tests.root_module.addImport("ast", ast_module);
    integration_tests.root_module.addImport("lexer", lexer_module);
    integration_tests.root_module.addImport("errors", errors_module);
    integration_tests.root_module.addImport("type_registry", type_registry_module);

    // Shape checker integration tests
    const shape_checker_integration_tests = b.addTest(.{
        .name = "shape_checker_integration_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/shape_checker_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // Inline flow extraction tests
    const inline_flow_tests = b.addTest(.{
        .name = "inline_flow_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/inline_flow_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    inline_flow_tests.root_module.addImport("parser", parser_module);
    inline_flow_tests.root_module.addImport("ast", ast_module);
    const run_inline_flow_tests = b.addRunArtifact(inline_flow_tests);

    // Purity helpers module (shared)
    const purity_helpers_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_passes/purity_helpers.zig"),
        .target = target,
        .optimize = optimize,
    });
    purity_helpers_module.addImport("ast", ast_module);
    purity_helpers_module.addImport("lexer", lexer_module);

    // Now that purity_helpers is defined, add it to tap_transformer and emitter_helpers
    tap_transformer_module.addImport("compiler_passes/purity_helpers", purity_helpers_module);
    emitter_helpers_module.addImport("compiler_passes/purity_helpers", purity_helpers_module);

    // Compiler passes modules
    const purity_analyzer_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_passes/purity_analyzer.zig"),
        .target = target,
        .optimize = optimize,
    });
    purity_analyzer_module.addImport("ast", ast_module);
    purity_analyzer_module.addImport("lexer", lexer_module);
    purity_analyzer_module.addImport("purity_helpers", purity_helpers_module);

    const effect_analyzer_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_passes/effect_analyzer.zig"),
        .target = target,
        .optimize = optimize,
    });
    effect_analyzer_module.addImport("ast", ast_module);
    effect_analyzer_module.addImport("purity_helpers", purity_helpers_module);
    effect_analyzer_module.addImport("purity_analyzer", purity_analyzer_module);

    // Enhanced AST visitor module
    const ast_visitor_enhanced_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_passes/ast_visitor_enhanced.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_visitor_enhanced_module.addImport("ast", ast_module);

    // Metadata aggregator module
    const metadata_aggregator_module = b.createModule(.{
        .root_source_file = b.path("src/compiler_passes/metadata_aggregator.zig"),
        .target = target,
        .optimize = optimize,
    });
    metadata_aggregator_module.addImport("ast", ast_module);
    metadata_aggregator_module.addImport("purity_analyzer", purity_analyzer_module);
    metadata_aggregator_module.addImport("effect_analyzer", effect_analyzer_module);

    // Purity analyzer tests
    const purity_analyzer_tests = b.addTest(.{
        .name = "purity_analyzer_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/purity_analyzer_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    purity_analyzer_tests.root_module.addImport("parser", parser_module);
    purity_analyzer_tests.root_module.addImport("ast", ast_module);
    purity_analyzer_tests.root_module.addImport("purity_analyzer", purity_analyzer_module);
    const run_purity_analyzer_tests = b.addRunArtifact(purity_analyzer_tests);

    const dead_strip_tests = b.addTest(.{
        .name = "dead_strip_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dead_strip.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    dead_strip_tests.root_module.addImport("ast", ast_module);
    dead_strip_tests.root_module.addImport("log", log_module);
    const run_dead_strip_tests = b.addRunArtifact(dead_strip_tests);

    // Compiler passes integration tests
    const compiler_passes_tests = b.addTest(.{
        .name = "compiler_passes_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/compiler_passes_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    compiler_passes_tests.root_module.addImport("parser", parser_module);
    compiler_passes_tests.root_module.addImport("ast", ast_module);
    compiler_passes_tests.root_module.addImport("purity_analyzer", purity_analyzer_module);
    compiler_passes_tests.root_module.addImport("effect_analyzer", effect_analyzer_module);
    const run_compiler_passes_tests = b.addRunArtifact(compiler_passes_tests);

    // Enhanced visitor tests
    const visitor_enhanced_tests = b.addTest(.{
        .name = "visitor_enhanced_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/visitor_enhanced_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    visitor_enhanced_tests.root_module.addImport("parser", parser_module);
    visitor_enhanced_tests.root_module.addImport("ast", ast_module);
    visitor_enhanced_tests.root_module.addImport("ast_visitor_enhanced", ast_visitor_enhanced_module);
    visitor_enhanced_tests.root_module.addImport("purity_analyzer", purity_analyzer_module);
    visitor_enhanced_tests.root_module.addImport("effect_analyzer", effect_analyzer_module);
    visitor_enhanced_tests.root_module.addImport("metadata_aggregator", metadata_aggregator_module);
    const run_visitor_enhanced_tests = b.addRunArtifact(visitor_enhanced_tests);

    shape_checker_integration_tests.root_module.addImport("parser", parser_module);
    shape_checker_integration_tests.root_module.addImport("shape_checker", shape_checker_module);
    shape_checker_integration_tests.root_module.addImport("ast", ast_module);

    // Full pipeline integration tests
    const full_pipeline_tests = b.addTest(.{
        .name = "full_pipeline_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/full_pipeline_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    full_pipeline_tests.root_module.addImport("parser", parser_module);
    full_pipeline_tests.root_module.addImport("shape_checker", shape_checker_module);
    full_pipeline_tests.root_module.addImport("ast_serializer", ast_serializer_module);

    const run_parser_tests = b.addRunArtifact(parser_tests);
    const run_ast_serializer_tests = b.addRunArtifact(ast_serializer_tests);
    const run_ast_json_tests = b.addRunArtifact(ast_json_tests);
    const run_errors_tests = b.addRunArtifact(errors_tests);
    const run_lexer_tests = b.addRunArtifact(lexer_tests);
    const run_shape_checker_tests = b.addRunArtifact(shape_checker_tests);
    const run_codegen_utils_tests = b.addRunArtifact(codegen_utils_tests);
    const run_tap_collector_tests = b.addRunArtifact(tap_collector_tests);
    const run_tap_codegen_tests = b.addRunArtifact(tap_codegen_tests);
    const run_visitor_emitter_tests = b.addRunArtifact(visitor_emitter_tests);
    const run_integration_tests = b.addRunArtifact(integration_tests);
    const run_shape_checker_integration_tests = b.addRunArtifact(shape_checker_integration_tests);
    const run_full_pipeline_tests = b.addRunArtifact(full_pipeline_tests);

    // Add immediate return tests
    const immediate_return_tests = b.addTest(.{
        .name = "immediate_return_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/immediate_return_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    immediate_return_tests.root_module.addImport("parser", parser_module);
    immediate_return_tests.root_module.addImport("ast", ast_module);
    immediate_return_tests.root_module.addImport("lexer", lexer_module);
    immediate_return_tests.root_module.addImport("errors", errors_module);
    immediate_return_tests.root_module.addImport("type_registry", type_registry_module);
    const run_immediate_return_tests = b.addRunArtifact(immediate_return_tests);

    // Add vertical POC tests
    const vertical_poc_tests = b.addTest(.{
        .name = "vertical_poc_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/vertical_poc_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    vertical_poc_tests.root_module.addImport("parser", parser_module);
    vertical_poc_tests.root_module.addImport("ast", ast_module);
    const run_vertical_poc_tests = b.addRunArtifact(vertical_poc_tests);

    // Add compile-time POC tests
    const comptime_poc_simple_tests = b.addTest(.{
        .name = "comptime_poc_simple_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/comptime_poc_simple.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_comptime_poc_simple_tests = b.addRunArtifact(comptime_poc_simple_tests);

    // Add coordinator tests
    const coordinator_tests = b.addTest(.{
        .name = "coordinator_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/coordinator_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    coordinator_tests.root_module.addImport("compiler_coordinator", coordinator_module);
    coordinator_tests.root_module.addImport("ast", ast_module);
    const run_coordinator_tests = b.addRunArtifact(coordinator_tests);

    // Add transform tests
    const transform_tests = b.addTest(.{
        .name = "transform_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/transform_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    transform_tests.root_module.addImport("ast", ast_module);
    transform_tests.root_module.addImport("ast_transform", ast_transform_module);
    transform_tests.root_module.addImport("ast_visitor", ast_visitor_module);
    transform_tests.root_module.addImport("transforms/inline_small_events.zig", inline_transform_module);
    const run_transform_tests = b.addRunArtifact(transform_tests);

    // Add file types tests
    const file_types_tests = b.addTest(.{
        .name = "file_types_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/file_types_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    file_types_tests.root_module.addImport("parser", parser_module);
    file_types_tests.root_module.addImport("ast_serializer", ast_serializer_module);
    const run_file_types_tests = b.addRunArtifact(file_types_tests);

    // Koru file extension recognition tests (file_types module)
    const file_extension_tests = b.addTest(.{
        .name = "file_extension_tests",
        .root_module = file_types_module,
    });
    const run_file_extension_tests = b.addRunArtifact(file_extension_tests);

    // Where clause tests
    const where_clause_tests = b.addTest(.{
        .name = "where_clause_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/where_clause_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    where_clause_tests.root_module.addImport("parser", parser_module);
    where_clause_tests.root_module.addImport("ast", ast_module);
    const run_where_clause_tests = b.addRunArtifact(where_clause_tests);

    // Expression parser tests
    const expression_parser_tests = b.addTest(.{
        .name = "expression_parser_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/expression_parser_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    expression_parser_tests.root_module.addImport("expression_parser", expression_parser_module);
    expression_parser_tests.root_module.addImport("ast", ast_module);
    const run_expression_parser_tests = b.addRunArtifact(expression_parser_tests);

    // Liquid template engine — inline tests (interpolation, if/for, and the
    // tree-walker primitives: case / render / const / filters).
    const liquid_tests = b.addTest(.{
        .name = "liquid_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/liquid.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_liquid_tests = b.addRunArtifact(liquid_tests);

    // Template processor — per-call template filters (parse_range, parse_fields).
    const template_processor_tests = b.addTest(.{
        .name = "template_processor_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/template_processor.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    template_processor_tests.root_module.addImport("ast", ast_module);
    template_processor_tests.root_module.addImport("liquid", liquid_module);
    template_processor_tests.root_module.addImport("log", log_module);
    template_processor_tests.root_module.addImport("errors", errors_module);
    template_processor_tests.root_module.addImport("struct_literal", struct_literal_module);
    template_processor_tests.root_module.addImport("codegen_utils", codegen_utils_module);
    const run_template_processor_tests = b.addRunArtifact(template_processor_tests);

    // JSON parser — parse real JSON into liquid records and walk it.
    const json_parser_tests = b.addTest(.{
        .name = "json_parser_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/json_parser.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    json_parser_tests.root_module.addImport("liquid", liquid_module);
    const run_json_parser_tests = b.addRunArtifact(json_parser_tests);

    // Struct-literal projector — parse Koru `{ name: expr }` into liquid records.
    const struct_literal_tests = b.addTest(.{
        .name = "struct_literal_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/struct_literal.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    struct_literal_tests.root_module.addImport("liquid", liquid_module);
    const run_struct_literal_tests = b.addRunArtifact(struct_literal_tests);

    // Expression purity tests
    const expression_purity_tests = b.addTest(.{
        .name = "expression_purity_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/expression_purity_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    expression_purity_tests.root_module.addImport("expression_parser", expression_parser_module);
    const run_expression_purity_tests = b.addRunArtifact(expression_purity_tests);

    // Expression codegen tests
    const expression_codegen_tests = b.addTest(.{
        .name = "expression_codegen_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/expression_codegen_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    expression_codegen_tests.root_module.addImport("ast", ast_module);
    expression_codegen_tests.root_module.addImport("expression_codegen", expression_codegen_module);
    const run_expression_codegen_tests = b.addRunArtifact(expression_codegen_tests);

    // Expression codegen compile tests (verifies generated code compiles)
    const expression_codegen_compile_tests = b.addTest(.{
        .name = "expression_codegen_compile_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/expression_codegen_compile_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    expression_codegen_compile_tests.root_module.addImport("ast", ast_module);
    expression_codegen_compile_tests.root_module.addImport("expression_codegen", expression_codegen_module);
    const run_expression_codegen_compile_tests = b.addRunArtifact(expression_codegen_compile_tests);

    // Where clause integration tests
    const where_clause_integration_tests = b.addTest(.{
        .name = "where_clause_integration_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/where_clause_integration_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    where_clause_integration_tests.root_module.addImport("parser", parser_module);
    where_clause_integration_tests.root_module.addImport("ast", ast_module);
    where_clause_integration_tests.root_module.addImport("expression_codegen", expression_codegen_module);
    const run_where_clause_integration_tests = b.addRunArtifact(where_clause_integration_tests);

    // Inline flow extraction tests
    const inline_flow_extraction_tests = b.addTest(.{
        .name = "inline_flow_extraction_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/inline_flow_extraction_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    inline_flow_extraction_tests.root_module.addImport("parser", parser_module);
    inline_flow_extraction_tests.root_module.addImport("ast", ast_module);
    const run_inline_flow_extraction_tests = b.addRunArtifact(inline_flow_extraction_tests);

    // Branch constructor expression tests
    const branch_constructor_expr_tests = b.addTest(.{
        .name = "branch_constructor_expr_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/branch_constructor_expr_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    branch_constructor_expr_tests.root_module.addImport("parser", parser_module);
    branch_constructor_expr_tests.root_module.addImport("ast", ast_module);
    const run_branch_constructor_expr_tests = b.addRunArtifact(branch_constructor_expr_tests);

    // Branch constructor edge case tests
    const branch_constructor_edge_tests = b.addTest(.{
        .name = "branch_constructor_edge_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/branch_constructor_edge_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    branch_constructor_edge_tests.root_module.addImport("parser", parser_module);
    branch_constructor_edge_tests.root_module.addImport("ast", ast_module);
    const run_branch_constructor_edge_tests = b.addRunArtifact(branch_constructor_edge_tests);

    // Bootstrap constraint tests
    const bootstrap_constraint_tests = b.addTest(.{
        .name = "bootstrap_constraint_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/bootstrap_constraint_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    bootstrap_constraint_tests.root_module.addImport("parser", parser_module);
    bootstrap_constraint_tests.root_module.addImport("ast", ast_module);
    bootstrap_constraint_tests.root_module.addImport("lexer", b.createModule(.{
        .root_source_file = b.path("src/lexer.zig"),
        .target = target,
        .optimize = optimize,
    }));
    bootstrap_constraint_tests.root_module.addImport("errors", errors_module);
    bootstrap_constraint_tests.root_module.addImport("type_registry", type_registry_module);
    bootstrap_constraint_tests.root_module.addImport("expression_parser", expression_parser_module);
    bootstrap_constraint_tests.root_module.addImport("union_collector", union_collector_module);
    bootstrap_constraint_tests.root_module.addImport("union_codegen", union_codegen_module);
    bootstrap_constraint_tests.root_module.addImport("expression_codegen", expression_codegen_module);
    const run_bootstrap_constraint_tests = b.addRunArtifact(bootstrap_constraint_tests);

    // Purity checker tests
    const purity_checker_tests = b.addTest(.{
        .name = "purity_checker_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/purity_checker_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    purity_checker_tests.root_module.addImport("parser", parser_module);
    purity_checker_tests.root_module.addImport("ast", ast_module);
    const run_purity_checker_tests = b.addRunArtifact(purity_checker_tests);
    const purity_checker_test_step = b.step("test-purity-checker", "Run purity checker tests");
    purity_checker_test_step.dependOn(&run_purity_checker_tests.step);

    // Tap transformer tests - AST transformation for zero-cost taps
    const tap_transformer_tests = b.addTest(.{
        .name = "tap_transformer_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tap_transformer_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    tap_transformer_tests.root_module.addImport("ast", ast_module);
    tap_transformer_tests.root_module.addImport("errors", errors_module);
    tap_transformer_tests.root_module.addImport("tap_transformer", tap_transformer_module);
    tap_transformer_tests.root_module.addImport("tap_registry", tap_registry_module);
    const run_tap_transformer_tests = b.addRunArtifact(tap_transformer_tests);

    // Transform pass runner tests - nested transform ordering and ownership boundaries
    const transform_pass_runner_tests = b.addTest(.{
        .name = "transform_pass_runner_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/transform_pass_runner_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    transform_pass_runner_tests.root_module.addImport("ast", ast_module);
    transform_pass_runner_tests.root_module.addImport("ast_functional", ast_functional_module);
    transform_pass_runner_tests.root_module.addImport("transform_pass_runner", transform_pass_runner_module);
    const run_transform_pass_runner_tests = b.addRunArtifact(transform_pass_runner_tests);
    const transform_pass_runner_test_step = b.step("test-transform-pass-runner", "Run transform pass runner tests");
    transform_pass_runner_test_step.dependOn(&run_transform_pass_runner_tests.step);

    const ast_functional_tests = b.addTest(.{
        .name = "ast_functional_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ast_functional_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    ast_functional_tests.root_module.addImport("ast", ast_module);
    ast_functional_tests.root_module.addImport("ast_functional", ast_functional_module);
    const run_ast_functional_tests = b.addRunArtifact(ast_functional_tests);
    const ast_functional_test_step = b.step("test-ast-functional", "Run ast_functional tests");
    ast_functional_test_step.dependOn(&run_ast_functional_tests.step);

    const ast_json_test_step = b.step("test-ast-json", "Run ast_json round-trip tests");
    ast_json_test_step.dependOn(&run_ast_json_tests.step);

    const ast_printer_tests = b.addTest(.{
        .name = "ast_printer_tests",
        .root_module = ast_printer_module,
    });
    const run_ast_printer_tests = b.addRunArtifact(ast_printer_tests);
    const ast_printer_test_step = b.step("test-ast-printer", "Run canonical printer round-trip tests");
    ast_printer_test_step.dependOn(&run_ast_printer_tests.step);

    // Phantom semantic checker tests - obligation tracking and @scope boundaries
    const phantom_semantic_checker_tests = b.addTest(.{
        .name = "phantom_semantic_checker_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/phantom_semantic_checker.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    phantom_semantic_checker_tests.root_module.addImport("ast", ast_module);
    phantom_semantic_checker_tests.root_module.addImport("ast_functional", ast_functional_module);
    phantom_semantic_checker_tests.root_module.addImport("errors", errors_module);
    phantom_semantic_checker_tests.root_module.addImport("phantom_parser", phantom_parser_module);
    phantom_semantic_checker_tests.root_module.addImport("log", log_module);
    phantom_semantic_checker_tests.root_module.addImport("type_identity", type_identity_module);
    const run_phantom_semantic_checker_tests = b.addRunArtifact(phantom_semantic_checker_tests);

    // Auto-discharge inserter tests - core phantom obligation matching tests
    const auto_discharge_inserter_tests = b.addTest(.{
        .name = "auto_discharge_inserter_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/auto_discharge_inserter_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    auto_discharge_inserter_tests.root_module.addImport("ast", ast_module);
    auto_discharge_inserter_tests.root_module.addImport("parser", parser_module);
    auto_discharge_inserter_tests.root_module.addImport("errors", errors_module);
    auto_discharge_inserter_tests.root_module.addImport("auto_discharge_inserter", auto_discharge_inserter_module);
    const run_auto_discharge_inserter_tests = b.addRunArtifact(auto_discharge_inserter_tests);
    const auto_discharge_test_step = b.step("test-auto-discharge", "Run auto-discharge inserter tests");
    auto_discharge_test_step.dependOn(&run_auto_discharge_inserter_tests.step);

    // AST transform tests — hoistInvariantLoopPrefix structural pins
    const ast_transform_tests = b.addTest(.{
        .name = "ast_transform_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ast_transform_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    ast_transform_tests.root_module.addImport("ast", ast_module);
    ast_transform_tests.root_module.addImport("parser", parser_module);
    ast_transform_tests.root_module.addImport("errors", errors_module);
    ast_transform_tests.root_module.addImport("ast_transform", ast_transform_module);
    const run_ast_transform_tests = b.addRunArtifact(ast_transform_tests);

    const type_identity_tests = b.addTest(.{
        .name = "type_identity_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/type_identity_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    type_identity_tests.root_module.addImport("type_identity", type_identity_module);
    type_identity_tests.root_module.addImport("ast", ast_module);
    type_identity_tests.root_module.addImport("module_resolver", module_resolver_module);
    const run_type_identity_tests = b.addRunArtifact(type_identity_tests);

    // Comptime evaluator tests — expression core of the comptime interpreter
    const comptime_eval_tests = b.addTest(.{
        .name = "comptime_eval_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/comptime_eval_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    comptime_eval_tests.root_module.addImport("ast", ast_module);
    comptime_eval_tests.root_module.addImport("expression_parser", expression_parser_module);
    comptime_eval_tests.root_module.addImport("comptime_eval", comptime_eval_module);
    const run_comptime_eval_tests = b.addRunArtifact(comptime_eval_tests);
    const comptime_eval_test_step = b.step("test-comptime-eval", "Run comptime evaluator tests");
    comptime_eval_test_step.dependOn(&run_comptime_eval_tests.step);

    // Phantom semantic checker integration tests - validates full type checking (base type + phantom state)
    const phantom_checker_integration_tests = b.addTest(.{
        .name = "phantom_checker_integration_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/phantom_semantic_checker_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    phantom_checker_integration_tests.root_module.addImport("ast", ast_module);
    phantom_checker_integration_tests.root_module.addImport("parser", parser_module);
    phantom_checker_integration_tests.root_module.addImport("errors", errors_module);
    phantom_checker_integration_tests.root_module.addImport("phantom_semantic_checker", phantom_semantic_checker_module);
    const run_phantom_checker_integration_tests = b.addRunArtifact(phantom_checker_integration_tests);
    const phantom_checker_test_step = b.step("test-phantom-checker", "Run phantom semantic checker integration tests");
    phantom_checker_test_step.dependOn(&run_phantom_checker_integration_tests.step);

    const flow_parser_tests = b.addTest(.{
        .name = "flow_parser_tests",
        .root_module = flow_parser_module,
    });
    const run_flow_parser_tests = b.addRunArtifact(flow_parser_tests);
    const flow_parser_test_step = b.step("test-flow-parser", "Run flow parser tests");
    flow_parser_test_step.dependOn(&run_flow_parser_tests.step);

    const regex_engine_tests = b.addTest(.{
        .name = "regex_engine_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/regex_engine.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_regex_engine_tests = b.addRunArtifact(regex_engine_tests);
    const regex_test_step = b.step("test-regex", "Run regex engine tests");
    regex_test_step.dependOn(&run_regex_engine_tests.step);

    const annotation_parser_tests = b.addTest(.{
        .name = "annotation_parser_tests",
        .root_module = annotation_parser_module,
    });
    const run_annotation_parser_tests = b.addRunArtifact(annotation_parser_tests);
    const annotation_parser_test_step = b.step("test-annotation-parser", "Run annotation parser tests");
    annotation_parser_test_step.dependOn(&run_annotation_parser_tests.step);

    const errors_test_step = b.step("test-errors", "Run diagnostic-sink tests");
    errors_test_step.dependOn(&run_errors_tests.step);

    // Package file emitter tests — emitted zon/build text shape (incl. the
    // .name sanitizer for non-identifier directory basenames)
    const emit_package_files_tests = b.addTest(.{
        .name = "emit_package_files_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/emit_package_files.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_emit_package_files_tests = b.addRunArtifact(emit_package_files_tests);
    const emit_package_files_test_step = b.step("test-emit-package-files", "Run package file emitter tests");
    emit_package_files_test_step.dependOn(&run_emit_package_files_tests.step);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_emit_package_files_tests.step);
    test_step.dependOn(&run_annotation_parser_tests.step);
    test_step.dependOn(&run_regex_engine_tests.step);
    test_step.dependOn(&run_flow_parser_tests.step);
    test_step.dependOn(&run_errors_tests.step);
    test_step.dependOn(&run_lexer_tests.step);
    test_step.dependOn(&run_parser_tests.step);
    test_step.dependOn(&run_ast_serializer_tests.step);
    test_step.dependOn(&run_ast_json_tests.step);
    test_step.dependOn(&run_ast_printer_tests.step);
    test_step.dependOn(&run_shape_checker_tests.step);
    test_step.dependOn(&run_codegen_utils_tests.step);
    test_step.dependOn(&run_tap_collector_tests.step);
    test_step.dependOn(&run_purity_checker_tests.step);
    test_step.dependOn(&run_tap_codegen_tests.step);
    test_step.dependOn(&run_tap_transformer_tests.step);
    test_step.dependOn(&run_transform_pass_runner_tests.step);
    test_step.dependOn(&run_ast_functional_tests.step);
    test_step.dependOn(&run_phantom_semantic_checker_tests.step);
    test_step.dependOn(&run_auto_discharge_inserter_tests.step);
    test_step.dependOn(&run_ast_transform_tests.step);
    test_step.dependOn(&run_type_identity_tests.step);
    test_step.dependOn(&run_visitor_emitter_tests.step);
    test_step.dependOn(&run_integration_tests.step);
    test_step.dependOn(&run_shape_checker_integration_tests.step);
    test_step.dependOn(&run_purity_analyzer_tests.step);
    test_step.dependOn(&run_dead_strip_tests.step);
    test_step.dependOn(&run_compiler_passes_tests.step);
    // Gated: visitor_enhanced tests exercise purity/effects metadata
    // analyzers and inline-flow-in-proc-body parsing — both feature surfaces
    // are in flux ("purity verification surface TBD" per project memory; inline
    // flows in proc bodies rejected at parser.zig:2042). Un-gate when both
    // land.
    _ = run_visitor_enhanced_tests;
    test_step.dependOn(&run_full_pipeline_tests.step);
    test_step.dependOn(&run_immediate_return_tests.step);
    test_step.dependOn(&run_vertical_poc_tests.step);
    test_step.dependOn(&run_comptime_poc_simple_tests.step);
    test_step.dependOn(&run_coordinator_tests.step);
    test_step.dependOn(&run_transform_tests.step);
    test_step.dependOn(&run_file_types_tests.step);
    test_step.dependOn(&run_file_extension_tests.step);
    test_step.dependOn(&run_where_clause_tests.step);
    test_step.dependOn(&run_expression_parser_tests.step);
    test_step.dependOn(&run_liquid_tests.step);
    test_step.dependOn(&run_template_processor_tests.step);
    test_step.dependOn(&run_json_parser_tests.step);
    test_step.dependOn(&run_struct_literal_tests.step);
    test_step.dependOn(&run_expression_purity_tests.step);
    test_step.dependOn(&run_expression_codegen_tests.step);
    test_step.dependOn(&run_expression_codegen_compile_tests.step);
    test_step.dependOn(&run_where_clause_integration_tests.step);

    // Gated: inline flows inside `~proc` bodies are currently rejected by
    // the parser (KORU003, see src/parser.zig:2042). These test files all
    // exercise that feature; un-gate them when the parser allows inline
    // flows in proc bodies again. Test files preserved so intent is documented.
    _ = run_inline_flow_tests;
    _ = run_inline_flow_extraction_tests;
    _ = run_branch_constructor_expr_tests;
    _ = run_branch_constructor_edge_tests;
    _ = run_bootstrap_constraint_tests;

    // End-to-end branch constructor test
    const end_to_end_branch_tests = b.addTest(.{
        .name = "end_to_end_branch_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/end_to_end_branch_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    end_to_end_branch_tests.root_module.addImport("parser", parser_module);
    end_to_end_branch_tests.root_module.addImport("ast", ast_module);
    end_to_end_branch_tests.root_module.addImport("union_codegen", union_codegen_module);
    end_to_end_branch_tests.root_module.addImport("ast_serializer", ast_serializer_module);
    const run_end_to_end_branch_tests = b.addRunArtifact(end_to_end_branch_tests);
    // Gated alongside the other inline-flow-in-proc-body tests above.
    _ = run_end_to_end_branch_tests;

    // Flow parser benchmark (zig build bench)
    const bench_exe = b.addExecutable(.{
        .name = "bench_flow_parser",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/bench_flow_parser.zig"),
            .target = target,
            .optimize = .ReleaseFast,
        }),
    });
    bench_exe.root_module.addImport("flow_parser", flow_parser_module);
    bench_exe.root_module.addImport("parser", parser_module);
    bench_exe.root_module.addImport("errors", errors_module);
    bench_exe.root_module.addImport("ast", ast_module);

    const run_bench = b.addRunArtifact(bench_exe);
    const bench_step = b.step("bench", "Run flow parser benchmark");
    bench_step.dependOn(&run_bench.step);

    // Pipeline breakdown benchmark (zig build bench-pipeline)
    const bench_pipeline_exe = b.addExecutable(.{
        .name = "bench_pipeline",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/bench_pipeline.zig"),
            .target = target,
            .optimize = .ReleaseFast,
        }),
    });
    bench_pipeline_exe.root_module.addImport("flow_parser", flow_parser_module);
    bench_pipeline_exe.root_module.addImport("parser", parser_module);
    bench_pipeline_exe.root_module.addImport("errors", errors_module);
    bench_pipeline_exe.root_module.addImport("ast", ast_module);

    const run_bench_pipeline = b.addRunArtifact(bench_pipeline_exe);
    const bench_pipeline_step = b.step("bench-pipeline", "Run pipeline breakdown benchmark");
    bench_pipeline_step.dependOn(&run_bench_pipeline.step);

    // ============================================================
    // libkoru-srclib.a — static library of compiler internals
    // ============================================================
    //
    // Per-user `./backend` executables (emitted by koruc) currently @import
    // src/*.zig modules directly, which means Zig pulls all of src/ into each
    // user's compilation unit (~11MB monolithic backend_zcu.o, ~3.5s incremental).
    //
    // This library packages those modules into a prebuilt .a so per-user builds
    // can link against it instead of recompiling src/ from source. Pairs with
    // the extern-decl refactor of generated backend.zig (Phase 2+ work).
    //
    // Phase 1 (this commit): just produce the .a, don't change consumer wiring.
    const koru_srclib_facade_module = b.createModule(.{
        .root_source_file = b.path("src/koru_lib_facade.zig"),
        .target = target,
        .optimize = optimize,
    });
    koru_srclib_facade_module.addImport("annotation_parser", annotation_parser_module);
    koru_srclib_facade_module.addImport("ast", ast_module);
    koru_srclib_facade_module.addImport("ast_functional", ast_functional_module);
    koru_srclib_facade_module.addImport("ast_serializer", ast_serializer_module);
    koru_srclib_facade_module.addImport("auto_discharge_inserter", auto_discharge_inserter_module);
    koru_srclib_facade_module.addImport("codegen_utils", codegen_utils_module);
    koru_srclib_facade_module.addImport("dead_strip", dead_strip_module);
    koru_srclib_facade_module.addImport("emit_build_zig", emit_build_zig_module);
    koru_srclib_facade_module.addImport("emitter_helpers", emitter_helpers_module);
    koru_srclib_facade_module.addImport("errors", errors_module);
    koru_srclib_facade_module.addImport("expression_parser", expression_parser_module);
    koru_srclib_facade_module.addImport("flow_checker", flow_checker_module);
    koru_srclib_facade_module.addImport("log", log_module);
    koru_srclib_facade_module.addImport("parser", parser_module);
    koru_srclib_facade_module.addImport("phantom_semantic_checker", phantom_semantic_checker_module);
    koru_srclib_facade_module.addImport("purity_analyzer", purity_analyzer_module);
    koru_srclib_facade_module.addImport("runtime_registry", runtime_registry_module);
    koru_srclib_facade_module.addImport("shape_checker", shape_checker_module);
    koru_srclib_facade_module.addImport("tap_registry", tap_registry_module);
    koru_srclib_facade_module.addImport("tap_transformer", tap_transformer_module);
    koru_srclib_facade_module.addImport("template_processor", template_processor_module);
    koru_srclib_facade_module.addImport("transform_pass_runner", transform_pass_runner_module);
    koru_srclib_facade_module.addImport("type_identity", type_identity_module);
    koru_srclib_facade_module.addImport("type_registry", type_registry_module);
    koru_srclib_facade_module.addImport("visitor_emitter", visitor_emitter_module);

    const koru_srclib = b.addLibrary(.{
        .name = "koru-srclib",
        .linkage = .static,
        .root_module = koru_srclib_facade_module,
    });
    b.installArtifact(koru_srclib);
}
