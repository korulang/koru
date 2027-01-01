const std = @import("std");
const log = @import("log");
const ast = @import("ast");
const emitter = @import("emitter_helpers");
const visitor_mod = @import("ast_visitor");
const tap_registry_module = @import("tap_registry");
const type_registry_module = @import("type_registry");
const annotation_parser = @import("annotation_parser");
const codegen_utils = @import("codegen_utils");
const file_types = @import("file_types");
const comptime_eval = @import("comptime_eval");
const struct_literal = @import("struct_literal");

/// Host lines follow the file extension. Proc tags resolve through std/target.
const ZIG_TARGET = "zig";

// Only the implementing proc can promise to synchronize its own host code.
// Keep threaded reachability intact so callees still get their own locks.
fn needsProcMutex(dirty: bool, recursive: bool, annotations: []const []const u8) bool {
    return dirty and !recursive and !annotation_parser.hasSimple(annotations, "threadsafe");
}

test "only an explicit threadsafe proc opts out of the dirty entry mutex" {
    const expect = std.testing.expect;
    try expect(needsProcMutex(true, false, &.{}));
    try expect(needsProcMutex(true, false, &.{ "pure", "threadsafe(false)" }));
    try expect(!needsProcMutex(true, false, &.{ "pure", "threadsafe" }));
    try expect(!needsProcMutex(false, false, &.{}));
    try expect(!needsProcMutex(true, true, &.{}));
}

/// Should this host_line be emitted into Zig output?
/// - Known non-zig host (`.kjs`, `.kc`, `.kgpu`) → false: their bytes are not
///   Zig and would produce invalid output (the bug 140_010 pins).
/// - `null` (synthesized `location.file == "generated"`, or pure `.k`
///   contract) → true: host-agnostic compiler infrastructure must still emit.
/// - `"zig"` → true.
/// The const name for a default-handler flow's ROOT invocation result: the
/// call-site `: bind` when present (bare-return chain heads reference it),
/// `result` otherwise (the branch-switch convention). A `_` bind is a
/// discard — `const _` is not legal Zig, so it keeps `result` and rides the
/// no-continuations discard guard.
fn defaultHandlerRootBind(inv: *const ast.Invocation) []const u8 {
    const rb = inv.return_binding orelse return "__koru_result";
    if (std.mem.eql(u8, rb, "_")) return "__koru_result";
    return rb;
}

/// `level * 4` spaces into `buf`, returned as the filled slice — the
/// stack-buffer indent string sites below all build the same way.
fn stackIndentSlice(buf: []u8, level: usize) []const u8 {
    const n = level * 4;
    @memset(buf[0..n], ' ');
    return buf[0..n];
}

/// A named label on a bare-return head is binding sugar for `: r`. The shape
/// checker already treats it that way — it skips tag rules for a bare-return
/// head because there are no tags to check — and 210_195 pins the lowering at a
/// top-level flow head. Returns the label's binding when a subflow head is that
/// shape, so the caller can alias it to the head result and pass the
/// continuation on as a void one.
///
/// THREE emission sites ask this question (the plain subflow impl, and the two
/// rooted default-handler paths). None of them may answer it privately: the
/// first two only ever handled the `: r` spelling, so the label spelling fell
/// through to a switch on a value carrying no tags at all, and Zig complained
/// that an enum literal is not an i64 — naming a generated file the author has
/// never opened. A fourth site will appear; it must call this, not copy it.
fn headLabelBindOnBareReturn(flow: *const ast.Flow, all_items: []const ast.Item) ?[]const u8 {
    // The `: r` spelling is already lowered by every caller.
    if (flow.inv().return_binding != null) return null;
    if (flow.body.continuations.len != 1) return null;
    const cont = &flow.body.continuations[0];
    if (cont.branch.len == 0 or cont.is_catchall) return null;
    const bind = cont.binding orelse return null;
    const decl = emitter.findEventDeclByPath(all_items, &flow.inv().path) orelse return null;
    // Bare return means one untagged outcome: a `-> T` with no branches to name.
    if (decl.return_type == null or decl.branches.len != 0) return null;
    return bind;
}

/// The continuation, restated as the void one the emitters already handle: the
/// label and its binding have been lifted onto the head, so what is left is
/// "and then run this".
fn voidifyHeadLabel(allocator: std.mem.Allocator, continuations: []const ast.Continuation) ![]ast.Continuation {
    const patched = try allocator.alloc(ast.Continuation, 1);
    patched[0] = continuations[0];
    patched[0].branch = "";
    patched[0].binding = null;
    return patched;
}

fn hostLineRoutesToZig(file: []const u8) bool {
    const host = file_types.hostLangOfFile(file) orelse return true;
    return std.mem.eql(u8, host, ZIG_TARGET);
}

// Sentinel value for tap function context (prevents infinite recursion)
const TAP_FUNCTION_CONTEXT: usize = 9999;

/// Extract declared name from a host line like "const name = ..." or "pub var foo = ..."
fn extractDeclaredName(content: []const u8) ?[]const u8 {
    var s = content;
    // Skip leading whitespace
    while (s.len > 0 and (s[0] == ' ' or s[0] == '\t')) s = s[1..];
    // Skip "pub "
    if (s.len >= 4 and std.mem.eql(u8, s[0..4], "pub ")) s = s[4..];
    // Skip whitespace after pub
    while (s.len > 0 and (s[0] == ' ' or s[0] == '\t')) s = s[1..];
    // Check for "const " or "var "
    if (s.len >= 6 and std.mem.eql(u8, s[0..6], "const ")) {
        s = s[6..];
    } else if (s.len >= 4 and std.mem.eql(u8, s[0..4], "var ")) {
        s = s[4..];
    } else {
        return null;
    }
    // Skip whitespace
    while (s.len > 0 and (s[0] == ' ' or s[0] == '\t')) s = s[1..];
    // Extract identifier (alphanumeric + underscore)
    var end: usize = 0;
    while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '_')) {
        end += 1;
    }
    if (end == 0) return null;
    return s[0..end];
}

const zigCodeMask = codegen_utils.zigCodeMask;

/// Net brace depth delta of a chunk of host code, counting only braces that
/// are code (not inside literals or comments).
fn braceDepthDelta(allocator: std.mem.Allocator, text: []const u8) !isize {
    const mask = try zigCodeMask(allocator, text);
    defer allocator.free(mask);
    var delta: isize = 0;
    for (text, mask) |c, in_code| {
        if (!in_code) continue;
        if (c == '{') delta += 1;
        if (c == '}') delta -= 1;
    }
    return delta;
}

/// Collect all module-level declared names from items in the same scope.
/// These are names that would cause Zig shadowing errors if used as local
/// bindings. Only depth-0 declarations count: a `const` local inside a host
/// `fn` body is invisible where the handler runs, and treating it as a
/// collision routes the proc body through textual rewriting for a shadow that
/// does not exist (230_016).
fn collectDeclaredNames(items: []const ast.Item, allocator: std.mem.Allocator) !std.ArrayList([]const u8) {
    var names = try std.ArrayList([]const u8).initCapacity(allocator, 0);
    var depth: isize = 0;
    for (items) |item| {
        switch (item) {
            .host_line => |hl| {
                if (depth == 0) {
                    if (extractDeclaredName(hl.content)) |name| {
                        try names.append(allocator, name);
                    }
                }
                depth += try braceDepthDelta(allocator, hl.content);
            },
            .inline_code => |ic| {
                if (depth == 0) {
                    if (extractDeclaredName(ic.code)) |name| {
                        try names.append(allocator, name);
                    }
                }
                depth += try braceDepthDelta(allocator, ic.code);
            },
            .host_type_decl => |htd| {
                try names.append(allocator, htd.name);
            },
            else => {},
        }
    }
    return names;
}

/// Check if a field name would shadow a module-level declaration
fn nameIsShadowed(name: []const u8, declared_names: []const []const u8) bool {
    for (declared_names) |dn| {
        if (std.mem.eql(u8, name, dn)) return true;
    }
    return false;
}

const replaceIdentifier = codegen_utils.replaceIdentifier;

/// Strip phantom type annotations from a type string
/// e.g., "*Resource<state!>" -> "*Resource", "[]const u8" -> "[]const u8"
fn stripPhantom(type_str: []const u8) []const u8 {
    if (type_str.len > 0 and type_str[type_str.len - 1] == '>') {
        var angle_depth: i32 = 0;
        var i = type_str.len - 1;
        while (i > 0) : (i -= 1) {
            if (type_str[i] == '>') {
                angle_depth += 1;
            } else if (type_str[i] == '<') {
                angle_depth -= 1;
                if (angle_depth == 0) {
                    if (i > 0) {
                        return type_str[0..i];
                    }
                    break;
                }
            }
        }
    }
    return type_str;
}

/// Escape one name character into a Zig-identifier-safe sequence. `*` keeps
/// the established `_star_` spelling; the rest cover the bracket tails a
/// spellable declaration name may carry (`gemv.kernel[*]` — the
/// parameter-marker — `close[!]`, `name[T:u32]`, `name[T:u32;N=5]`).
fn mangledNameEscape(c: u8) ?[]const u8 {
    return switch (c) {
        '*' => "_star_",
        '[' => "_lb_",
        ']' => "_rb_",
        ':' => "_colon_",
        '!' => "_bang_",
        ';' => "_semi_",
        ',' => "_comma_",
        '=' => "_eq_",
        else => null,
    };
}

/// Write a path segment with special chars mangled to valid Zig identifiers
/// e.g., "log" -> "log", "*" -> "_star_", "foo.bar" -> "foo_bar"
fn writeMangledSegment(code_emitter: *emitter.CodeEmitter, segment: []const u8) !void {
    var start: usize = 0;
    for (segment, 0..) |c, i| {
        if (mangledNameEscape(c)) |esc| {
            // Write everything before the escaped char
            if (i > start) {
                try code_emitter.write(segment[start..i]);
            }
            try code_emitter.write(esc);
            start = i + 1;
        } else if (c == '.') {
            // Replace dots with underscores for valid Zig identifiers
            if (i > start) {
                try code_emitter.write(segment[start..i]);
            }
            try code_emitter.write("_");
            start = i + 1;
        } else if (c == '-') {
            // Kebab `-` → `_`: `-` is a legal Koru name-char but not a Zig
            // identifier char (D2: snake for the Zig target). No-op for the
            // entire snake corpus, so this cannot affect existing tests.
            if (i > start) {
                try code_emitter.write(segment[start..i]);
            }
            try code_emitter.write("_");
            start = i + 1;
        }
    }
    // Write any remaining characters after last special char
    if (start < segment.len) {
        try code_emitter.write(segment[start..]);
    }
}

/// Emit the mangled handler-path prefix for `path`: sanitized module
/// qualifier + '.', then segments joined by '_'. Callers append
/// `_event.handler(`, `_event.`, or a variant name.
fn writeMangledHandlerPrefix(
    code_emitter: *emitter.CodeEmitter,
    path: *const ast.DottedPath,
    main_module_name: ?[]const u8,
) !void {
    if (path.module_qualifier) |mq| {
        try emitter.writeModulePath(code_emitter, mq, main_module_name);
        try code_emitter.write(".");
    }
    for (path.segments, 0..) |seg, idx| {
        if (idx > 0) try code_emitter.write("_");
        try writeMangledSegment(code_emitter, seg);
    }
}

/// Emit inline statement code dedented and reindented to current emitter level.
fn emitInlineStmtDedented(code_emitter: *emitter.CodeEmitter, inline_code: []const u8) !void {
    // Build current indent string (4 spaces per level).
    var indent_buf: [64]u8 = undefined;
    const indent_str = stackIndentSlice(&indent_buf, code_emitter.indent_level);

    // Find minimum indentation across non-empty lines.
    var min_indent: usize = std.math.maxInt(usize);
    var i: usize = 0;
    while (i < inline_code.len) {
        var line_end = i;
        while (line_end < inline_code.len and inline_code[line_end] != '\n') {
            line_end += 1;
        }

        var j = i;
        var count: usize = 0;
        while (j < line_end and (inline_code[j] == ' ' or inline_code[j] == '\t')) : (j += 1) {
            count += 1;
        }
        if (j < line_end) {
            if (count < min_indent) min_indent = count;
        }

        i = line_end;
        if (i < inline_code.len and inline_code[i] == '\n') i += 1;
    }
    if (min_indent == std.math.maxInt(usize)) min_indent = 0;

    // Emit lines with dedent + current indent.
    i = 0;
    while (i < inline_code.len) {
        var line_end = i;
        while (line_end < inline_code.len and inline_code[line_end] != '\n') {
            line_end += 1;
        }

        // Check if line has non-whitespace content.
        var has_content = false;
        var k = i;
        while (k < line_end) : (k += 1) {
            if (inline_code[k] != ' ' and inline_code[k] != '\t') {
                has_content = true;
                break;
            }
        }

        if (has_content) {
            try code_emitter.write(indent_str);
            var start = i;
            var skipped: usize = 0;
            while (start < line_end and skipped < min_indent and (inline_code[start] == ' ' or inline_code[start] == '\t')) {
                start += 1;
                skipped += 1;
            }
            try code_emitter.write(inline_code[start..line_end]);
        }

        try code_emitter.write("\n");
        i = line_end;
        if (i < inline_code.len and inline_code[i] == '\n') i += 1;
    }
}

/// Use EmitMode from emitter_helpers to avoid duplication
pub const EmitMode = emitter.EmitMode;

/// Visitor-based orchestrator that uses the emitter library to generate code
/// This replaces the massive procedural emitter in compiler_bootstrap.kz
pub const VisitorEmitter = struct {
    code_emitter: *emitter.CodeEmitter,
    allocator: std.mem.Allocator,
    all_items: []const ast.Item,
    flow_counter: usize,
    handlers_sf_counter: usize,
    handlers_xm_counter: usize,
    tap_registry: *tap_registry_module.TapRegistry,
    type_registry: *type_registry_module.TypeRegistry,
    emit_mode: EmitMode,
    emitting_from_main: bool, // Track if we're emitting any items from main module
    main_module_name: ?[]const u8, // Main module name for qualifying unqualified events in taps
    current_module_name: ?[]const u8, // Current module being emitted (for variant registry lookups)
    current_module_prefix: ?[]const u8, // Current Zig module path prefix (e.g., "koru_orisha")
    module_comptime_flows: std.ArrayList(ComptimeFlowCall), // Collected comptime flow calls from modules
    module_runtime_flows: std.ArrayList([]const u8), // Collected runtime flow calls from library modules
    module_teardown_flows: std.ArrayList([]const u8), // [teardown]-marked module flows — run AFTER the entry's flows (store disposal, 115_018)
    koru_start_flow_name: ?[]const u8, // Name of koru:start meta-event flow (if present)
    koru_end_flow_name: ?[]const u8, // Name of koru:end meta-event flow (if present)
    /// The host emitter's primary tag, overridable for target-specific emission.
    lang: []const u8,
    /// True for `koruc lib`: emit C-ABI `export fn` wrappers for the entry
    /// module's `pub` events, so the object is callable from C and from any
    /// language that speaks it. Assigned after init, like `lang`.
    library: bool = false,

    const ComptimeFlowCall = struct {
        call_path: []const u8,
        returns_program: bool,
    };

    const ModuleNode = struct {
        name: []const u8,
        modules: std.ArrayList(*const ast.ModuleDecl),
        children: std.ArrayList(*ModuleNode),
        allocator: std.mem.Allocator,

        fn init(allocator: std.mem.Allocator, name: []const u8) !ModuleNode {
            return .{
                .name = name,
                .modules = try std.ArrayList(*const ast.ModuleDecl).initCapacity(allocator, 0),
                .children = try std.ArrayList(*ModuleNode).initCapacity(allocator, 0),
                .allocator = allocator,
            };
        }

        fn getOrCreateChild(self: *ModuleNode, allocator: std.mem.Allocator, name: []const u8) !*ModuleNode {
            for (self.children.items) |child| {
                if (std.mem.eql(u8, child.name, name)) {
                    return child;
                }
            }

            const new_node = try allocator.create(ModuleNode);
            new_node.* = try ModuleNode.init(allocator, name);
            try self.children.append(self.allocator, new_node);
            return new_node;
        }
    };

    pub fn init(allocator: std.mem.Allocator, code_emitter: *emitter.CodeEmitter, all_items: []const ast.Item, tap_registry: *tap_registry_module.TapRegistry, type_registry: *type_registry_module.TypeRegistry, emit_mode: EmitMode) VisitorEmitter {
        return .{
            .code_emitter = code_emitter,
            .allocator = allocator,
            .all_items = all_items,
            .flow_counter = 0,
            .handlers_sf_counter = 0,
            .handlers_xm_counter = 0,
            .tap_registry = tap_registry,
            .type_registry = type_registry,
            .emit_mode = emit_mode,
            .emitting_from_main = false, // Will be set during emit()
            .main_module_name = null, // Will be set during emit()
            .current_module_name = null, // Set during module emission
            .current_module_prefix = null,
            .module_comptime_flows = .empty,
            .module_runtime_flows = .empty,
            .module_teardown_flows = .empty,
            .koru_start_flow_name = null, // Will be set if koru:start flow is emitted
            .koru_end_flow_name = null, // Will be set if koru:end flow is emitted
            .lang = emitter.proc_targets.primary orelse "",
        };
    }

    /// Check if an item should be filtered out based on emit mode and annotations
    /// Delegates to emitter.shouldFilter to avoid code duplication
    fn shouldFilter(item_annotations: []const []const u8, module_annotations: []const []const u8, module_path: []const u8, mode: EmitMode) bool {
        return emitter.shouldFilter(item_annotations, module_annotations, module_path, mode);
    }

    /// Recursively collect all modules that should be emitted, including nested ones.
    fn collectModulesRecursively(
        self: *VisitorEmitter,
        items: []const ast.Item,
        modules: *std.ArrayList(*const ast.ModuleDecl),
    ) !void {
        // IMPORTANT: Use indexing to get stable pointers, not loop-local copies
        for (0..items.len) |idx| {
            if (items[idx] == .module_decl) {
                const module = &items[idx].module_decl;

                // Check if this module should be emitted
                const module_should_emit = !shouldFilter(&[_][]const u8{}, module.annotations, module.canonical_path, self.emit_mode);
                const has_emittable_items = moduleHasEmittableItems(module, self.emit_mode);

                // runtime_only: a [comptime|runtime] module whose only remaining
                // surface is consumed transforms (print.blk and friends) is not
                // a runtime module. Collecting it would weld the comptime
                // engines — `@import("ast")`, `__printInterpolate` — into the
                // program unit after they already ran. comptime_only / all keep
                // the old `module_should_emit or has_emittable_items` so the
                // backend still sees those engines.
                const collect = if (self.emit_mode == .runtime_only)
                    has_emittable_items
                else
                    module_should_emit or has_emittable_items;
                if (collect) {
                    try modules.append(self.allocator, module);
                }

                // Recursively check nested modules (from imports)
                try self.collectModulesRecursively(module.items, modules);
            }
        }
    }

    /// A `[transform]` / `[norun]` event already ran (or never will at
    /// runtime). Counting it as runtime surface is what welded print's
    /// comptime engines into Hello World's program unit.
    fn annotationsAreConsumedCompilerSurface(annotations: []const []const u8, mode: EmitMode) bool {
        if (mode != .runtime_only) return false;
        return annotation_parser.hasPart(annotations, "transform") or
            annotation_parser.hasPart(annotations, "norun");
    }

    /// Check if a module contains ANY items that should be emitted in the current mode.
    /// This allows modules to be emitted even if they have [comptime] annotation,
    /// as long as they contain [runtime] events/procs.
    /// Index every module in the tree by logical name, emittable or not.
    fn indexModulesByName(
        map: *std.StringHashMap(*const ast.ModuleDecl),
        items: []const ast.Item,
    ) !void {
        for (0..items.len) |idx| {
            if (items[idx] == .module_decl) {
                const module = &items[idx].module_decl;
                try map.put(module.logical_name, module);
                try indexModulesByName(map, module.items);
            }
        }
    }

    /// The base type name a signature type string names, or null when the
    /// spelling is not a plain identifier (compound expressions name no
    /// single home). Strips pointer/slice/optional prefixes, a trailing
    /// phantom `<...>`, and any module qualification.
    fn signatureBaseName(type_name: []const u8) ?[]const u8 {
        var t = std.mem.trim(u8, type_name, " \t");
        if (std.mem.indexOfScalar(u8, t, '<')) |lt| t = std.mem.trim(u8, t[0..lt], " \t");
        const prefixes = [_][]const u8{ "[]const ", "?*const ", "*const ", "[]", "?*", "?", "*" };
        strip: while (true) {
            for (prefixes) |prefix| {
                if (std.mem.startsWith(u8, t, prefix)) {
                    t = t[prefix.len..];
                    continue :strip;
                }
            }
            break;
        }
        var start: usize = 0;
        for (t, 0..) |c, i| {
            if (c == '.' or c == ':') start = i + 1;
        }
        t = t[start..];
        if (t.len == 0) return null;
        for (t) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return null;
        }
        return t;
    }

    /// The module qualifier a signature type names, normalized to dotted
    /// logical-name spelling — `std.mem.Allocator` → `std.mem`, `orisha:X` →
    /// `orisha`. Null for bare types: a bare name has no qualifier and falls
    /// back to the first-wins host_type_homes map.
    fn signatureModuleQualifier(allocator: std.mem.Allocator, type_name: []const u8) !?[]const u8 {
        var t = std.mem.trim(u8, type_name, " \t");
        if (std.mem.indexOfScalar(u8, t, '<')) |lt| t = std.mem.trim(u8, t[0..lt], " \t");
        const prefixes = [_][]const u8{ "[]const ", "?*const ", "*const ", "[]", "?*", "?", "*" };
        strip: while (true) {
            for (prefixes) |prefix| {
                if (std.mem.startsWith(u8, t, prefix)) {
                    t = t[prefix.len..];
                    continue :strip;
                }
            }
            break;
        }
        var last_sep: ?usize = null;
        for (t, 0..) |c, i| {
            if (c == '.' or c == ':') last_sep = i;
        }
        const sep = last_sep orelse return null;
        const qual = try allocator.dupe(u8, t[0..sep]);
        for (qual) |*c| {
            if (c.* == ':' or c.* == '/') c.* = '.';
        }
        return qual;
    }

    /// Would this event emit in the current mode? Mirrors visitItem's early
    /// returns so the type scan only counts signatures that actually reach the
    /// emitted file.
    fn eventSignatureEmits(self: *VisitorEmitter, event: *const ast.EventDecl, module_annotations: []const []const u8) bool {
        if (shouldFilter(event.annotations, module_annotations, event.module, self.emit_mode)) return false;
        if (annotationsAreConsumedCompilerSurface(event.annotations, self.emit_mode)) return false;
        for (event.input.fields) |field| {
            // Only `Program` is genuinely compile-time — the AST cannot exist
            // at runtime. `Source`/`Expression` fields carry captured text and
            // emit at runtime like any other param (parser.zig: "an Expression
            // is just another way to pass a string"). The interpreter's wire
            // reads their InputFieldSpec type_name to direct a field's
            // admitted spelling — the decl must exist for the scope registry
            // to dispatch to it.
            if (std.mem.indexOf(u8, field.type, "Program") != null) {
                return self.emit_mode != .runtime_only;
            }
        }
        return true;
    }

    /// Collect the base type names named by the emitted signatures in `items`
    /// (event inputs, bare returns, branch payloads, host type fields).
    /// module_decl items are skipped — their surface is scanned when (and if)
    /// the module is collected.
    fn collectSignatureBaseTypes(
        self: *VisitorEmitter,
        set: *std.StringHashMap(void),
        qualified: *std.StringHashMap(void),
        items: []const ast.Item,
        module_annotations: []const []const u8,
        scanning_module: ?[]const u8,
    ) !void {
        const noteType = struct {
            fn go(s: *VisitorEmitter, set_: *std.StringHashMap(void), qual_set: *std.StringHashMap(void), ty: []const u8, module_path: ?[]const u8, scanning: ?[]const u8) !void {
                // Brace-led type text is a field list, not a type atom:
                // decompose it through the one field parser so qualifiers
                // inside record-return and inline-record fields pin their
                // home module like any flat field type does.
                {
                    var t0 = std.mem.trim(u8, ty, " \t");
                    if (t0.len > 0 and t0[0] == '!') t0 = std.mem.trim(u8, t0[1..], " \t");
                    if (t0.len > 0 and t0[0] == '{') {
                        const fields = struct_literal.parseFields(s.allocator, t0) catch |e| {
                            if (e == error.OutOfMemory) return e;
                            @panic("koru: `{`-led signature type passed the parser but failed parseFields");
                        };
                        for (fields) |f| try go(s, set_, qual_set, f.value, null, scanning);
                        return;
                    }
                }
                // A field's split-out module path names its home directly —
                // resolved/canonicalized fields carry `*Item` bare in .type
                // with the qualifier in .module_path. Feeding that bare base
                // to the first-wins homes map lets the injected std.compiler
                // import claim any user type sharing an ast name (`Item`,
                // `Program`, `Source`) and backfill the whole compiler
                // module — test-gen bodies and all — into the emitted
                // program, where its `log`/`ast` bindings dangle.
                if (module_path) |mp| {
                    const q = try s.allocator.dupe(u8, mp);
                    for (q) |*c| {
                        if (c.* == ':' or c.* == '/') c.* = '.';
                    }
                    try qual_set.put(q, {});
                    return;
                }
                // A qualified spelling names its own module — `std.mem.Allocator`
                // is zig's, `orisha.Request` is orisha's. Feeding its LAST segment
                // to the bare-name homes map lets any module's private alias
                // (`const Allocator = std.mem.Allocator`) weld itself in as the
                // type's home.
                if (try signatureModuleQualifier(s.allocator, ty)) |q| {
                    try qual_set.put(q, {});
                    return;
                }
                if (signatureBaseName(ty)) |b| {
                    // A bare name in a module's own signature is module-local:
                    // bare cross-module refs are refused (220_031), so when the
                    // module being scanned declares the name itself its home IS
                    // that module — already collected — and the first-wins homes
                    // map must not get a say.
                    if (scanning) |scan_name| {
                        if (emitter.host_type_decl_sites) |sites| {
                            if (sites.get(b)) |mods| {
                                for (mods.items) |mod| {
                                    if (type_registry_module.moduleNamesMatch(mod, scan_name)) return;
                                }
                            }
                        }
                    }
                    try set_.put(b, {});
                }
            }
        }.go;
        for (items) |*item| {
            switch (item.*) {
                .event_decl => |*event| {
                    if (!self.eventSignatureEmits(event, module_annotations)) continue;
                    // Captured fields (`is_source`/`is_expression`) emit as
                    // builtins — `__koru_ast.Source`, `[]const u8` — no module
                    // home to collect. Letting them reach the homes map
                    // backfills whichever module merely ALIASES the spelling
                    // (`const Source = ast.Source` in std.compiler) and welds
                    // that module's bodies into the emitted program.
                    for (event.input.fields) |f| {
                        if (f.is_source or f.is_expression) continue;
                        // Compiler-machine fields (a `reporter` opting the
                        // event's transform into diagnostics) inject into the
                        // transform ABI only; their declared type homes in
                        // std.compiler, which must never weld into emitted
                        // runtime output.
                        if (std.mem.eql(u8, f.name, "reporter") and
                            std.mem.indexOf(u8, f.type, "ErrorReporter") != null) continue;
                        try noteType(self, set, qualified, f.type, f.module_path, scanning_module);
                    }
                    if (event.return_type) |rt| try noteType(self, set, qualified, rt, null, scanning_module);
                    for (event.branches) |branch| {
                        for (branch.payload.fields) |f| {
                            if (f.is_source or f.is_expression) continue;
                            try noteType(self, set, qualified, f.type, f.module_path, scanning_module);
                        }
                        if (branch.resume_type) |rt| try noteType(self, set, qualified, rt, null, scanning_module);
                    }
                },
                .host_type_decl => |*ht| {
                    for (ht.shape.fields) |f| {
                        if (f.is_source or f.is_expression) continue;
                        try noteType(self, set, qualified, f.type, f.module_path, scanning_module);
                    }
                },
                else => {},
            }
        }
    }

    /// Backfill module collection for type homes. `moduleHasEmittableItems`
    /// counts runtime surface only, so a module whose whole contribution is a
    /// host type — declared by a host line, named by an emitted signature via
    /// host_type_homes — is dropped while references to it still emit as
    /// `koru_<mod>.<T>`, which dangles. Collect any module that is the home of
    /// a referenced type, iterating to a fixpoint because an added module's own
    /// signatures can name further homes.
    fn collectTypeHomeModules(
        self: *VisitorEmitter,
        items: []const ast.Item,
        module_annotations: []const []const u8,
        modules: *std.ArrayList(*const ast.ModuleDecl),
    ) !void {
        const homes = emitter.host_type_homes orelse return;

        var by_name = std.StringHashMap(*const ast.ModuleDecl).init(self.allocator);
        defer by_name.deinit();
        try indexModulesByName(&by_name, items);

        var collected = std.StringHashMap(void).init(self.allocator);
        defer collected.deinit();
        for (modules.items) |m| try collected.put(m.logical_name, {});

        var referenced = std.StringHashMap(void).init(self.allocator);
        defer referenced.deinit();
        var qualified = std.StringHashMap(void).init(self.allocator);
        defer qualified.deinit();

        var added = true;
        while (added) {
            added = false;
            referenced.clearRetainingCapacity();
            qualified.clearRetainingCapacity();
            try self.collectSignatureBaseTypes(&referenced, &qualified, items, module_annotations, null);
            for (modules.items) |m| {
                try self.collectSignatureBaseTypes(&referenced, &qualified, m.items, m.annotations, m.logical_name);
            }
            var qit = qualified.keyIterator();
            while (qit.next()) |q| {
                if (collected.contains(q.*)) continue;
                const module = by_name.get(q.*) orelse continue;
                try modules.append(self.allocator, module);
                try collected.put(q.*, {});
                added = true;
            }
            var it = referenced.keyIterator();
            while (it.next()) |base| {
                const home = homes.get(base.*) orelse continue;
                if (home.len == 0 or collected.contains(home)) continue;
                const module = by_name.get(home) orelse continue;
                try modules.append(self.allocator, module);
                try collected.put(home, {});
                added = true;
            }
        }
    }

    fn moduleHasEmittableItems(module: *const ast.ModuleDecl, mode: EmitMode) bool {
        for (module.items) |item| {
            switch (item) {
                .event_decl => |event| {
                    if (annotationsAreConsumedCompilerSurface(event.annotations, mode)) continue;
                    // Check if this event should be emitted
                    if (!emitter.shouldFilter(event.annotations, module.annotations, module.canonical_path, mode)) {
                        return true;
                    }
                },
                .proc_decl => |proc| {
                    // Procs emit inside their event, never as a module-level
                    // reason to keep the module. Counting them here is what
                    // kept io.kz in Hello World after print.blk was consumed.
                    if (mode == .runtime_only) continue;
                    if (annotationsAreConsumedCompilerSurface(proc.annotations, mode)) continue;
                    // Check if this proc should be emitted
                    if (!emitter.shouldFilter(proc.annotations, module.annotations, module.canonical_path, mode)) {
                        return true;
                    }
                },
                .flow => |flow| {
                    // User runtime flows live in the entry file. A stdlib
                    // module-level flow is compile-time (build:variants,
                    // transform sites). Counting them kept io.kz in Hello
                    // World after every runtime event was stripped.
                    if (mode == .runtime_only) continue;
                    if (annotationsAreConsumedCompilerSurface(flow.annotations, mode)) continue;
                    // Check if this flow should be emitted
                    if (!emitter.shouldFilter(flow.annotations, module.annotations, module.canonical_path, mode)) {
                        return true;
                    }
                },
                else => {},
            }
        }
        return false;
    }

    /// Check if we're emitting ANY items from main module (events, flows, etc.)
    /// Used to determine if host_lines from main should be emitted
    /// IMPORTANT: Only checks top-level items, NOT imported modules
    fn scanEmittingFromMain(self: *VisitorEmitter, source_file: *const ast.Program) bool {
        for (source_file.items) |item| {
            switch (item) {
                .event_decl => |event| {
                    // Comptime-only is EXPLICIT: `[comptime]`/`[norun]`, or a
                    // `Program`-typed param (the metacircular compiler AST).
                    // `Expression`/`Source` params do NOT imply comptime — they
                    // are just captured strings and can lower to runtime code
                    // (e.g. `~if`/`~for` templates).
                    var has_comptime_params = annotation_parser.hasPart(event.annotations, "comptime") or
                        annotation_parser.hasPart(event.annotations, "norun");
                    if (!has_comptime_params) {
                        for (event.input.fields) |field| {
                            if (std.mem.indexOf(u8, field.type, "Program") != null) {
                                has_comptime_params = true;
                                break;
                            }
                        }
                    }

                    // Check if this event would be emitted
                    if (!has_comptime_params) {
                        if (!shouldFilter(event.annotations, source_file.module_annotations, event.module, self.emit_mode)) {
                            return true; // Found an emittable event!
                        }
                    } else {
                        // Event has comptime params - emitted in comptime_only mode
                        if (self.emit_mode != .runtime_only) {
                            return true;
                        }
                    }
                },
                .flow => |flow| {
                    // Check if flow invokes comptime event
                    const invokes_comptime_event = self.flowInvokesComptimeEvent(&flow, source_file.items);

                    if (invokes_comptime_event) {
                        // Comptime flows are NEVER emitted as Zig code - run_pass executes from AST
                        // Skip them in the scan (don't count as emittable items)
                        // (continue to next item)
                    } else {
                        // Normal runtime flow: apply standard filtering
                        if (!shouldFilter(&[_][]const u8{}, source_file.module_annotations, flow.module, self.emit_mode)) {
                            return true; // Found emittable runtime flow!
                        }
                    }
                },
                .proc_decl => {
                    // Procs are tied to events - if event is emitted, proc is too
                    // So we don't need to check procs separately
                },
                .module_decl => {
                    // Skip imported modules - we only care about main module items
                    // Imported modules have their own host_line filtering logic
                },
                else => {},
            }
        }
        return false; // No emittable items from main
    }

    /// Result of scanning for metatypes in AST
    /// Also collects events/branches for Transition enum generation
    const MetatypeScanResult = struct {
        profile: bool = false,
        transition: bool = false,
        audit: bool = false,
        // Events and branches found in metatype_binding steps (for Transition enums)
        // Use Managed variant for simpler API (stores allocator internally)
        events: std.array_list.Managed([]const u8),
        branches: std.array_list.Managed([]const u8),

        fn init(allocator: std.mem.Allocator) MetatypeScanResult {
            return .{
                .events = std.array_list.Managed([]const u8).init(allocator),
                .branches = std.array_list.Managed([]const u8).init(allocator),
            };
        }

        fn deinit(self: *MetatypeScanResult) void {
            self.events.deinit();
            self.branches.deinit();
        }

        fn addEvent(self: *MetatypeScanResult, event: []const u8) !void {
            if (event.len == 0) return;
            // Check for duplicates
            for (self.events.items) |e| {
                if (std.mem.eql(u8, e, event)) return;
            }
            try self.events.append(event);
        }

        fn addBranch(self: *MetatypeScanResult, branch: []const u8) !void {
            // Check for duplicates (empty branches are valid - void events)
            for (self.branches.items) |b| {
                if (std.mem.eql(u8, b, branch)) return;
            }
            try self.branches.append(branch);
        }

        fn merge(self: *MetatypeScanResult, other: *const MetatypeScanResult) !void {
            if (other.profile) self.profile = true;
            if (other.transition) self.transition = true;
            if (other.audit) self.audit = true;
            for (other.events.items) |e| try self.addEvent(e);
            for (other.branches.items) |b| try self.addBranch(b);
        }
    };

    /// Scan AST items for metatype_binding steps to detect Profile/Transition/Audit metatypes
    /// Also collects events and branches for building EventEnum/BranchEnum
    /// This is needed because ~tap() transforms the AST directly without using the tap registry
    fn scanForMetatypes(items: []const ast.Item, allocator: std.mem.Allocator, main_module_name: ?[]const u8) !MetatypeScanResult {
        var result = MetatypeScanResult.init(allocator);
        for (items) |item| {
            switch (item) {
                .flow => |flow| {
                    // The continuations dispatch on the flow HEAD's event — it
                    // is the source a metatype catch-all references.
                    var found = try scanContinuationsForMetatypes(flow.body.continuations, allocator, items, main_module_name, &flow.inv().path);
                    defer found.deinit();
                    try result.merge(&found);
                },
                .module_decl => |mod| {
                    var nested = try scanForMetatypes(mod.items, allocator, main_module_name);
                    defer nested.deinit();
                    try result.merge(&nested);
                },
                // immediate_impl has no continuations to scan for metatypes.
                // Flow-based impls (impl_of != null) are already caught by .flow above.
                .immediate_impl => {},
                else => {},
            }
        }
        return result;
    }

    fn scanContinuationsForMetatypes(
        conts: []const ast.Continuation,
        allocator: std.mem.Allocator,
        items: []const ast.Item,
        main_module_name: ?[]const u8,
        /// The event whose arms these continuations dispatch on — the source a
        /// metatype catch-all constructor references; null when the level has
        /// no invocation (a synthesized preamble chain).
        source_path: ?*const ast.DottedPath,
    ) !MetatypeScanResult {
        var result = MetatypeScanResult.init(allocator);
        for (conts) |cont| {
            if (cont.node) |step| {
                if (step == .metatype_binding) {
                    const mb = step.metatype_binding;
                    if (std.mem.eql(u8, mb.metatype, "Profile")) {
                        result.profile = true;
                    } else if (std.mem.eql(u8, mb.metatype, "Transition")) {
                        result.transition = true;
                        // Collect events and branches for Transition enum
                        try result.addEvent(mb.source_event); // source_event is non-optional
                        if (mb.dest_event) |dst| try result.addEvent(dst); // dest_event is optional
                        try result.addBranch(mb.branch);
                    } else if (std.mem.eql(u8, mb.metatype, "Audit")) {
                        result.audit = true;
                    }
                }
            }
            // Check for residual metatype (|* Audit e |>, |* Profile p |>, etc.)
            if (cont.is_catchall) {
                if (cont.catchall_metatype) |metatype| {
                    if (std.mem.eql(u8, metatype, "Profile")) {
                        result.profile = true;
                    } else if (std.mem.eql(u8, metatype, "Transition")) {
                        result.transition = true;
                        // The catch-all's constructor references enum literals
                        // for BOTH the source event and each OPTIONAL branch it
                        // fires on (210_017) — the EventEnum/BranchEnum must
                        // contain them or `taps.Transition` cannot compile.
                        if (source_path) |sp| {
                            const canonical = emitter.buildCanonicalEventName(sp, allocator, main_module_name) catch null;
                            if (canonical) |c| {
                                defer allocator.free(c);
                                // addEvent BORROWS (the metatype_binding callers
                                // pass AST-owned names) — dupe the temporary.
                                const owned = try allocator.dupe(u8, c);
                                try result.addEvent(owned);
                            }
                            if (emitter.findEventDeclByPath(items, sp)) |ed| {
                                for (ed.branches) |b| {
                                    if (b.is_optional) try result.addBranch(b.name);
                                }
                            }
                        }
                    } else if (std.mem.eql(u8, metatype, "Audit")) {
                        result.audit = true;
                    }
                }
            }
            // Recurse into nested continuations; a nested invocation becomes
            // the new dispatch source for its children.
            if (cont.continuations.len > 0) {
                const child_source = if (cont.node) |n|
                    (if (n == .invocation) &n.invocation.path else source_path)
                else
                    source_path;
                var found = try scanContinuationsForMetatypes(cont.continuations, allocator, items, main_module_name, child_source);
                defer found.deinit();
                try result.merge(&found);
            }
        }
        return result;
    }

    /// Emit code for a Program using the visitor pattern
    pub fn emit(self: *VisitorEmitter, source_file: *const ast.Program) !void {
        // TODO: Use the visitor pattern properly with context threading
        // For now, we iterate manually to avoid the context threading complexity

        log.debug("\n==== VisitorEmitter.emit() START ====\n", .{});
        log.debug("Total items in source_file: {}\n", .{source_file.items.len});
        if (log.level == .debug) {
            for (source_file.items, 0..) |item, idx| {
                log.debug("  [{}] Item type: {s}\n", .{ idx, @tagName(item) });
                if (item == .flow) {
                    log.debug("       Flow invokes: {s}\n", .{item.flow.inv().path.segments[0]});
                }
                if (item == .parse_error) {
                    log.debug("       PARSE ERROR MESSAGE: {s}\n", .{item.parse_error.message});
                    log.debug("       Raw text: {s}\n", .{item.parse_error.raw_text});
                }
            }
        }

        // Store main_module_name for use in tap canonical event naming
        self.main_module_name = source_file.main_module_name;

        // Build the type→module registry over this program's host declarations
        // and publish it for writeFieldType's base-type home resolution. Built
        // from all_items (the final, post-transform item list) so synthesized
        // declarations like std/store's entity alias are visible.
        const homes_ptr = try self.allocator.create(type_registry_module.HostTypeHomes);
        homes_ptr.* = try type_registry_module.buildHostTypeHomes(self.allocator, self.all_items);
        emitter.host_type_homes = homes_ptr;
        // The set-valued counterpart: module-local-first emission (a KORU115-
        // legal bare type emits against the WRITING module's own declaration)
        // asks the SET of declaring modules, which the first-wins map above
        // cannot answer on a collision. Same lifetime as the homes map.
        const sites_ptr = try self.allocator.create(type_registry_module.HostTypeDeclSites);
        sites_ptr.* = try type_registry_module.buildHostTypeDeclSites(self.allocator, self.all_items);
        emitter.host_type_decl_sites = sites_ptr;
        defer {
            emitter.host_type_homes = null;
            emitter.host_type_decl_sites = null;
            emitter.current_writer_module = null;
            homes_ptr.deinit();
            self.allocator.destroy(homes_ptr);
            type_registry_module.deinitHostTypeDeclSites(self.allocator, sites_ptr);
            self.allocator.destroy(sites_ptr);
        }

        // PRE-SCAN: Determine if we're emitting ANY items from main module
        // This determines whether main module host_lines should be emitted
        self.emitting_from_main = self.scanEmittingFromMain(source_file);
        log.debug("Emitting from main module: {}\n", .{self.emitting_from_main});

        var modules = try std.ArrayList(*const ast.ModuleDecl).initCapacity(self.allocator, 0);
        defer modules.deinit(self.allocator);

        // Collect ALL modules recursively (including nested ones from imports)
        // This is important because nested modules like std.control need to be checked too
        try self.collectModulesRecursively(source_file.items, &modules);

        // A module that contributes ONLY a host type an emitted signature names
        // (a foreign-registered struct in a .kz with no runtime items — 667_005)
        // still owns that type's emitted spelling (`*File` ->
        // `*koru_app.koru_lib.File`); collect it or the qualified reference
        // dangles. Fixpoint: a backfilled module's own signatures can reach
        // further homes.
        try self.collectTypeHomeModules(source_file.items, source_file.module_annotations, &modules);

        // Emit main_module struct start. CompilerEnv is pub only for the
        // comptime_only emission (backend_output_emitted.zig) so phantom_semantic_checker
        // and friends can see it via @hasDecl(root, ...) when they're compiled
        // as part of that addObject. See emitMainModuleStart docstring.
        const needs_flat_lane_stack = emitter.moduleNeedsFlatLaneStack(self.all_items, self.allocator, self.main_module_name);
        try emitter.emitMainModuleStart(self.code_emitter, self.emit_mode == .comptime_only, needs_flat_lane_stack);
        self.code_emitter.indent_level = 1; // Set indent for main_module contents

        // Deferred module-level decls: effect-arm Handlers structs whose
        // bodies capture enclosing-scope bindings emit as generic `Caps`
        // factories at module level (CodeEmitter.deferred) — their member
        // fns must live outside any flow fn or their capture aliases
        // shadow the enclosing fn's locals (the Zig no-shadow rule is the
        // whole wall this channel exists to route around).
        var module_decls = try emitter.CodeEmitter.initGrowable(self.allocator, 16 * 1024);
        defer self.allocator.free(module_decls.buffer);
        module_decls.indent_level = 1; // main_module body indent
        const saved_deferred = self.code_emitter.deferred;
        self.code_emitter.deferred = &module_decls;
        defer self.code_emitter.deferred = saved_deferred;

        // Phase 1: Emit all declarations inside main_module (events, procs, flows, etc.)
        for (source_file.items) |*item| {
            try self.visitItem(item, source_file.module_annotations, source_file.items);
        }

        // Phase 1.6: Generate tap functions (event observers)
        // These wrap tap continuations and are called at tap injection points

        // Check tap registry for metatype usage (old tap transformer)
        // AND scan AST for metatype_binding steps (new ~tap() library syntax)
        // These are "magical ambient types" emitted at top level when needed
        var ast_metatypes = try scanForMetatypes(self.all_items, self.allocator, self.main_module_name);
        defer ast_metatypes.deinit();
        const has_base_transition = self.tap_registry.hasTransitionTaps() or ast_metatypes.transition;
        const has_profiling_transition = self.tap_registry.hasProfileTaps() or ast_metatypes.profile;
        const has_audit_transition = self.tap_registry.hasAuditTaps() or ast_metatypes.audit;
        const has_taps = self.tap_registry.entries.items.len > 0;
        // AST-collected events/branches from metatype_binding steps (for ~tap() library syntax)
        const has_ast_events_or_branches = ast_metatypes.events.items.len > 0 or ast_metatypes.branches.items.len > 0;

        // Emit TapRegistry if there are any taps (inside main_module)
        if (has_taps) {
            try emitter.emitTapRegistryPlaceholder(self.code_emitter);
        }

        // Emit ALL tap functions at main_module level (including from modules)
        // Taps are universal observers and need to be globally accessible
        var tap_counter: usize = 0;
        var ctx = emitter.EmissionContext{
            .allocator = self.allocator,
            .indent_level = 1,
            .ast_items = self.all_items, // Full AST for event declaration lookup
            .is_sync = true, // Tap functions call handlers synchronously (no try/!)
            .tap_registry = self.tap_registry,
            .type_registry = self.type_registry,
            .main_module_name = self.main_module_name,
            .emit_mode = self.emit_mode,
            .module_annotations = source_file.module_annotations,
        };
        try emitter.emitAllTaps(self.code_emitter, &ctx, source_file.items, &tap_counter);

        // Close main_module struct. The deferred channel is NOT flushed
        // here: cross-module claim-impl handlers emit during
        // emitModuleHierarchy — after this close — and a flush inside
        // main_module would strand their factories (400_236). They flush
        // at file scope below instead.
        self.code_emitter.indent_level = 0; // Reset indent before closing main_module
        try emitter.emitMainModuleEnd(self.code_emitter);

        // Emit module hierarchy as SIBLINGS to main_module
        try self.emitModuleHierarchy(modules.items, source_file.module_annotations);

        // Flush deferred module-level decls (captured-binding Handlers
        // factories) at FILE scope. Decl order in Zig is lazy, so the
        // trailing position is legal, and file scope is the only placement
        // an unqualified `__HandlersCaps_*` reference resolves from both
        // main_module's fns and sibling module handlers.
        if (module_decls.pos > 0) {
            self.code_emitter.indent_level = 0;
            try self.code_emitter.write(module_decls.buffer[0..module_decls.pos]);
            try self.code_emitter.write("\n");
        }

        // A LIBRARY's door: one C-ABI `export fn` per entry-module `pub` event.
        // Keeping the symbol (the root rule) and being able to CALL it are two
        // different problems; this is the second, and the Zig side of what the
        // JS emitter does with named exports.
        if (self.library) try self.emitCAbiExports(source_file.items);

        // ========================================================================
        // MODULE-LEVEL INFRASTRUCTURE (taps namespace with metatypes)
        // ========================================================================
        // Taps are compiler infrastructure, not user code, so they live at module level
        // This must come AFTER Phase 1 (where getMatchingTaps populates the registry)
        // and AFTER main_module (so we can reference events/branches)

        // Emit top-level std import for meta-event taps (Profile uses std.time.nanoTimestamp)
        // We use __koru_std to avoid shadowing std imports in modules
        // In comptime mode, the backend preamble already defines __koru_std, so skip
        if ((has_profiling_transition or has_audit_transition) and self.emit_mode != .comptime_only) {
            try self.code_emitter.write("const __koru_std = @import(\"std\");\n");
        }

        // Emit taps namespace at MODULE LEVEL (compiler infrastructure)
        // Includes: EventEnum, BranchEnum, Transition, Profile, Audit metatypes
        const has_registry_events_or_branches = if (has_taps) blk: {
            const events = try self.tap_registry.getReferencedEvents();
            defer self.tap_registry.allocator.free(events);
            const branches = try self.tap_registry.getReferencedBranches();
            defer self.tap_registry.allocator.free(branches);
            break :blk events.len > 0 or branches.len > 0;
        } else false;

        // Events/branches can come from tap_registry (old style) OR AST metatype_binding (new ~tap() style)
        const has_referenced_events_or_branches = has_registry_events_or_branches or has_ast_events_or_branches;

        // Only emit Transition metatype if we have EventEnum/BranchEnum to reference
        const can_emit_transition = has_base_transition and has_referenced_events_or_branches;
        if (has_referenced_events_or_branches or has_base_transition or has_profiling_transition or has_audit_transition) {
            try emitter.emitTapsNamespace(self.code_emitter, self.tap_registry, can_emit_transition, has_profiling_transition, has_audit_transition, ast_metatypes.events.items, ast_metatypes.branches.items);
        }

        // Phase 2: Generate main function that calls flows OR comptime_main for comptime flows
        // Runtime mode: emit main() that calls flow0(), flow1(), etc.
        // Comptime mode: emit comptime_main() that calls comptime_flow0(), comptime_flow1(), etc.
        if (self.emit_mode == .comptime_only) {
            // ========================================================================
            // COMPTIME MODE: Emit comptime_main() that calls all comptime flows
            // Returns *const Program — comptime flows may modify the AST
            // ========================================================================
            try self.code_emitter.write("pub fn comptime_main(program: *const __koru_ast.Program, allocator: __koru_std.mem.Allocator) *const __koru_ast.Program {\n");
            self.code_emitter.indent();

            // Thread program through comptime flows (program-returning flows update it)
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("var current_program = program;\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &current_program;\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &allocator;\n");

            // Emit calls to all comptime flows in sequence
            // IMPORTANT: Only call flows that were actually emitted (skip [norun])
            var i: usize = 0;
            for (source_file.items) |item| {
                if (item == .flow) {
                    const flow = item.flow;
                    // Impl flows are handled by the abstract event handler, not as standalone
                    if (flow.impl_of != null) continue;
                    const invokes_comptime_event = self.flowInvokesComptimeEvent(&flow, source_file.items);

                    // Only emit calls to comptime flows that are not [norun] or [transform]
                    if (invokes_comptime_event) {
                        // Interpreter-owned flows (foldable, walkable, or
                        // walker-entered subflow definitions) were never
                        // emitted as comptime_flowN (see visitItem) — skip
                        // their calls too, or the numbering desyncs.
                        if (comptime_eval.flowIsInterpreterOwned(self.all_items, &flow)) {
                            continue;
                        }
                        // Check if this flow invokes a [norun] or [transform] event
                        const event_decl = self.findEventDeclInItems(self.all_items, &flow.inv().path);
                        var flow_returns_program = false;
                        if (event_decl) |decl| {
                            const is_norun = annotation_parser.hasPart(decl.annotations, "norun");
                            if (is_norun) {
                                // Only allow [comptime|norun] events that have proc handlers.
                                // Data-storage events (template:define, build:command.sh) have no proc.
                                const is_comptime_event = annotation_parser.hasPart(decl.annotations, "comptime");
                                const has_proc = self.eventHasProcHandler(&flow.inv().path);
                                if (!(is_comptime_event and has_proc)) {
                                    continue;
                                }
                                // [comptime|norun] with proc: allow — should be called from comptime_main
                            }
                            const is_transform = annotation_parser.hasPart(decl.annotations, "transform");
                            if (is_transform) {
                                // [transform] flows are handled by run_pass(), skip calling them
                                continue;
                            }
                            // Check if event returns a program
                            for (decl.branches) |branch| {
                                for (branch.payload.fields) |field| {
                                    if (std.mem.eql(u8, field.name, "program")) {
                                        flow_returns_program = true;
                                        break;
                                    }
                                }
                                if (flow_returns_program) break;
                            }
                        }

                        try self.code_emitter.writeIndent();
                        if (flow_returns_program) {
                            // Thread program through: capture return value
                            try self.code_emitter.write("current_program = main_module.comptime_flow");
                        } else {
                            try self.code_emitter.write("main_module.comptime_flow");
                        }
                        var num_buf: [32]u8 = undefined;
                        const num_str = try std.fmt.bufPrint(&num_buf, "{}", .{i});
                        try self.code_emitter.write(num_str);
                        if (flow_returns_program) {
                            try self.code_emitter.write("(current_program, allocator);\n");
                        } else {
                            try self.code_emitter.write("(current_program, allocator);\n");
                        }
                        i += 1;
                    }
                }
            }

            // Also call comptime flows from imported modules
            for (self.module_comptime_flows.items) |flow_info| {
                try self.code_emitter.writeIndent();
                if (flow_info.returns_program) {
                    try self.code_emitter.write("current_program = ");
                }
                try self.code_emitter.write(flow_info.call_path);
                try self.code_emitter.write("(current_program, allocator);\n");
            }

            // Return the (potentially modified) program
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("return current_program;\n");

            // Close comptime_main()
            self.code_emitter.dedent();
            try self.code_emitter.write("}\n");

            // THE THUNK LAW table: every [comptime] event with a compiled
            // proc handler becomes callable from the Stage C interpreter.
            try self.emitComptimeThunkTable();
        } else {
            // ========================================================================
            // RUNTIME MODE: Emit main() that calls all runtime flows
            // ========================================================================
            try emitter.emitMainFunctionStart(self.code_emitter);

            // META-EVENT: koru:start and koru:end taps now in AST via tap_transformer

            // Check for user-defined main() and count flows
            // CRITICAL: Only count items that will ACTUALLY be emitted (respect filtering!)
            var has_user_main = false;
            var flow_count: usize = 0;
            for (source_file.items) |item| {
                switch (item) {
                    .host_line => |line| {
                        // Check if this line will be filtered out
                        if (shouldFilter(&[_][]const u8{}, source_file.module_annotations, line.module, self.emit_mode)) {
                            continue; // Skip filtered lines
                        }
                        // Check if this is a main function definition
                        if (line.content.len >= 11 and std.mem.eql(u8, line.content[0..11], "pub fn main")) {
                            has_user_main = true;
                        }
                    },
                    .flow => |flow| {
                        // Impl flows are handled by the abstract event handler, not counted
                        if (flow.impl_of != null) continue;

                        // Check if transform already ran (look for @pass_ran annotation)
                        var has_pass_ran = false;
                        for (flow.inv().marks) |mark| {
                            if (std.mem.startsWith(u8, mark, "@pass_ran")) {
                                has_pass_ran = true;
                                break;
                            }
                        }
                        const is_transformed = flow.inline_body != null or flow.preamble_code != null or has_pass_ran;

                        // Check if flow invokes comptime event (implicitly comptime)
                        const invokes_comptime_event = self.flowInvokesComptimeEvent(&flow, source_file.items);

                        // Apply same filtering logic as visitItem()
                        // Transformed flows bypass filtering
                        const should_skip = if (is_transformed)
                            false
                        else if (!invokes_comptime_event)
                            shouldFilter(&[_][]const u8{}, source_file.module_annotations, flow.module, self.emit_mode)
                        else
                            self.emit_mode == .runtime_only;

                        if (should_skip) {
                            continue; // Skip filtered flows
                        }

                        // Skip meta-event flows in count (they're not user flows)
                        const is_meta_event = flow.inv().path.module_qualifier != null and
                            std.mem.eql(u8, flow.inv().path.module_qualifier.?, "koru") and
                            flow.inv().path.segments.len == 1 and
                            (std.mem.eql(u8, flow.inv().path.segments[0], "start") or
                                std.mem.eql(u8, flow.inv().path.segments[0], "end"));

                        if (!is_meta_event) {
                            flow_count += 1;
                        }
                    },
                    .native_loop => {
                        // NativeLoop IR nodes are optimized flows - count them!
                        flow_count += 1;
                    },
                    else => {},
                }
            }

            // If user defined main and no flows, delegate to main_module.main()
            if (has_user_main and flow_count == 0) {
                try self.code_emitter.write("    main_module.main();\n");
            } else {
                // Call koru:start meta-event flow if it exists (fires profiler header, etc.)
                if (self.koru_start_flow_name) |_| {
                    try self.code_emitter.write("    main_module.koru_start_flow();\n");
                }

                // Call runtime flows from library modules FIRST: a module's
                // top-level flows are its initialization, and the importer's
                // flows must see a world that already exists (seeding a store
                // at module top level is the shape — 690_305).
                for (self.module_runtime_flows.items) |call| {
                    try self.code_emitter.write("    ");
                    try self.code_emitter.write(call);
                    try self.code_emitter.write("();\n");
                }

                // Emit user flow calls
                // CRITICAL: Only emit calls to flows that were ACTUALLY emitted (respect filtering!)
                var i: usize = 0;
                for (source_file.items) |item| {
                    switch (item) {
                        .flow => |flow| {
                            // Impl flows are handled by the abstract event handler, not called standalone
                            if (flow.impl_of != null) continue;

                            // `[declaration]` flows (e.g. `const`) emit container-scope
                            // decls, not a callable flow function — no main() call, and
                            // no `i++` so flow numbering stays in sync with phase 1.
                            if (self.findEventDeclInItems(self.all_items, &flow.inv().path)) |decl| {
                                if (annotation_parser.hasPart(decl.annotations, "declaration")) continue;
                            }

                            // CRITICAL: Check if transform already ran (look for @pass_ran annotation)
                            var has_pass_ran = false;
                            for (flow.inv().marks) |mark| {
                                if (std.mem.startsWith(u8, mark, "@pass_ran")) {
                                    has_pass_ran = true;
                                    break;
                                }
                            }
                            const is_transformed = flow.inline_body != null or flow.preamble_code != null or has_pass_ran;

                            // Check if flow invokes comptime event (implicitly comptime)
                            const invokes_comptime_event = self.flowInvokesComptimeEvent(&flow, source_file.items);

                            // Apply same filtering logic as visitItem()
                            // BUT: transformed flows bypass filtering
                            const should_skip = if (is_transformed)
                                false // Never skip transformed flows
                            else if (!invokes_comptime_event)
                                shouldFilter(&[_][]const u8{}, source_file.module_annotations, flow.module, self.emit_mode)
                            else
                                self.emit_mode == .runtime_only;

                            if (should_skip) {
                                continue; // Skip filtered flows
                            }

                            // Skip meta-event flows (they're called explicitly)
                            const is_meta_event = flow.inv().path.module_qualifier != null and
                                std.mem.eql(u8, flow.inv().path.module_qualifier.?, "koru") and
                                flow.inv().path.segments.len == 1 and
                                (std.mem.eql(u8, flow.inv().path.segments[0], "start") or
                                    std.mem.eql(u8, flow.inv().path.segments[0], "end"));

                            if (is_meta_event) {
                                continue; // Skip - called explicitly
                            }

                            try emitter.emitFlowCallInMain(self.code_emitter, i);
                            i += 1;
                        },
                        .native_loop => {
                            // NativeLoop IR nodes are optimized flows - call them!
                            try emitter.emitFlowCallInMain(self.code_emitter, i);
                            i += 1;
                        },
                        else => {},
                    }
                }

                // Module [teardown] flows run LAST among user code: disposal
                // after the entry's flows, still before koru:end and the
                // leak check (115_018).
                for (self.module_teardown_flows.items) |call| {
                    try self.code_emitter.write("    ");
                    try self.code_emitter.write(call);
                    try self.code_emitter.write("();\n");
                }

                // Call koru:end meta-event flow if it exists (fires profiler footer, etc.)
                if (self.koru_end_flow_name) |_| {
                    try self.code_emitter.write("    main_module.koru_end_flow();\n");
                }
            }

            // META-EVENT: koru:end taps now in AST via tap_transformer

            // LEAK CHECK: Debug-mode audit. Release folds the call and the
            // counter increments at comptime (`builtin.mode == .Debug`), so
            // shipping and `--release=fast` benchmarks do not pay a global RMW
            // per alloc. Debug remains the suite's judge: a leak exits 1.
            // Pin: 310_125. Unikernel wrappers that call `koru_leak_check`
            // from their own entry keep a comptime no-op in Release.
            //
            // HOW it reports is a fact about the target, not about the check,
            // and WHERE it lives is a fact about the entry point. Both now sit
            // in `koru_leak_check` (emitMainModuleStart), because a program
            // without a `main` — a unikernel calling the flows from its own
            // entry — had this check emitted and never executed. `main` is one
            // caller of it, not its home. The limitation it can and cannot
            // report is documented at that definition; read it there before
            // trusting a green run on a target with no debugger.
            try self.code_emitter.write("    if (comptime @import(\"builtin\").mode == .Debug) koru_leak_check();\n");

            // Close regular main()
            try emitter.emitMainFunctionEnd(self.code_emitter);

            // Test discovery block - enables zig test to find tests nested in main_module
            try self.code_emitter.write("\ntest {\n    @import(\"std\").testing.refAllDeclsRecursive(@This());\n}\n");

            // `emitMainModuleStart` writes `const __koru_ast = @import("ast");`
            // into the runtime file unconditionally — load-bearing only when
            // the text below it actually references `__koru_ast.` (a Source
            // field type or captured-source literal). With none, the import is
            // a corpse: the user program gains the compiler's own AST module
            // for nothing, which 010_000's post-validation pins. Same text gate
            // the build-exe fallback applies to its module cluster.
            const text = self.code_emitter.buffer[0..self.code_emitter.pos];
            if (std.mem.indexOf(u8, text, "__koru_ast.") == null) {
                const alias = "const __koru_ast = @import(\"ast\");\n";
                if (std.mem.indexOf(u8, text, alias)) |at| {
                    std.mem.copyForwards(u8, self.code_emitter.buffer[at..], text[at + alias.len ..]);
                    self.code_emitter.pos -= alias.len;
                }
            }
        }
    }

    fn visitItem(self: *VisitorEmitter, item: *const ast.Item, module_annotations: []const []const u8, items_to_search: []const ast.Item) !void {
        switch (item.*) {
            .event_decl => |*event| {
                // Compiler infrastructure and phase annotations apply to all events,
                // including those with comptime parameters (ProgramAST, Source, etc.)
                if (shouldFilter(event.annotations, module_annotations, event.module, self.emit_mode)) {
                    // A `~[transform]proc` on an ordinary runtime event is still
                    // comptime machinery: run_pass()'s registration table references
                    // `<event>_event` whether or not the event itself survives this
                    // phase's filter — dropping it here dangles the registry.
                    if (self.emit_mode == .runtime_only or
                        emitter.findTransformProc(items_to_search, event.path.segments) == null) return;
                }
                if (annotationsAreConsumedCompilerSurface(event.annotations, self.emit_mode)) {
                    return;
                }

                // Check if this tor has comptime parameters (Program)
                // Tors carrying `Program` are implicitly comptime — the AST
                // does not exist at runtime. `Source`/`Expression` fields are
                // captured text, not timing: an unannotated tor declaring them
                // emits at runtime and transports what the call site wrote.
                var has_comptime_params = false;
                for (event.input.fields) |field| {
                    if (std.mem.indexOf(u8, field.type, "Program") != null) {
                        has_comptime_params = true;
                        break;
                    }
                }

                // Events with comptime params are implicitly comptime
                if (has_comptime_params and self.emit_mode == .runtime_only) {
                    return;
                }

                try self.emitEventDecl(event, items_to_search);
            },
            .host_line => |*line| {
                // Host_lines (imports, type defs, constants) are MODULE-LEVEL dependencies
                // Emit inside the appropriate module struct (module isolation)

                // Route by host language: skip lines whose host isn't Zig (e.g. a
                // `.kjs` companion in a contract-split stem). Synthesized lines
                // (`file == "generated"`) pass through unchanged.
                if (!hostLineRoutesToZig(line.location.file)) return;

                const is_main_module = module_annotations.len == 0;

                if (is_main_module) {
                    // Main module: emit hostlines if ANY items from main are being emitted
                    // This ensures comptime events have access to module-level constants
                    // If emitting_from_main is false, apply filtering (no main items = no hostlines needed)
                    if (!self.emitting_from_main) {
                        if (shouldFilter(&[_][]const u8{}, module_annotations, line.module, self.emit_mode)) {
                            return;
                        }
                    }
                } else {
                    // Imported module - always filter based on module annotations
                    if (shouldFilter(&[_][]const u8{}, module_annotations, line.module, self.emit_mode)) {
                        return;
                    }
                }

                // `$mod.` strips to bare: host lines emit inside their own
                // module's container, where module decls are in lexical
                // scope — the same rule proc bodies get (400_189).
                const host_body = try emitter.rewriteModToBare(self.allocator, line.content);
                try emitter.emitHostLine(self.code_emitter, host_body);
                self.allocator.free(host_body);
            },
            .comment => {
                // Semantic twin of comment host_lines — metadata for tooling,
                // never emitted. The bytes already reached the host through
                // the host_line items (or are .k trivia dead_strip removes).
            },
            .host_type_decl => |*host_type| {
                // HostTypeDecl doesn't have module info, and they're typically user-defined
                // Skip filtering and emit directly

                // Emit: pub const {name} = struct { ... };
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("pub const ");
                try self.code_emitter.write(host_type.name);
                try self.code_emitter.write(" = struct {\n");

                self.code_emitter.indent_level += 1;

                // Emit each field
                for (host_type.shape.fields) |field| {
                    try self.code_emitter.writeIndent();
                    try emitter.writeBranchName(self.code_emitter, field.name);
                    try self.code_emitter.write(": ");
                    try emitter.writeFieldType(self.code_emitter, field, self.main_module_name);
                    try self.code_emitter.write(",\n");
                }

                self.code_emitter.indent_level -= 1;
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("};\n");
            },
            .flow => |flow| {
                // Flows with impl_of are implementation overrides — they're emitted
                // inside the abstract event handler, not as standalone functions.
                if (flow.impl_of != null) return;

                // Flows are emitted during Phase 1 (declarations)

                // Check if this flow invokes an event with comptime parameters OR has norun annotation
                // Flows that invoke comptime events are implicitly comptime themselves
                const invokes_comptime_event = self.flowInvokesComptimeEvent(&flow, items_to_search);

                // Special handling for [norun] and [transform] flows - these are never emitted as comptime flows
                // EXCEPTION: If the flow has inline_body OR preamble_code OR @pass_ran annotation, the transform already ran and we MUST emit it
                // Note: @pass_ran is parametrized like @pass_ran("transform"), so check for prefix
                var has_pass_ran = false;
                for (flow.inv().marks) |mark| {
                    if (std.mem.startsWith(u8, mark, "@pass_ran")) {
                        has_pass_ran = true;
                        break;
                    }
                }
                const is_transformed = flow.inline_body != null or flow.preamble_code != null or has_pass_ran;
                const event_decl = self.findEventDeclInItems(self.all_items, &flow.inv().path);
                if (event_decl) |decl| {
                    const is_norun = annotation_parser.hasPart(decl.annotations, "norun");
                    if (is_norun and !is_transformed) {
                        // [norun] events should not be emitted as runtime code.
                        // BUT [comptime|norun] events WITH proc handlers need comptime emission.
                        // Events without procs (e.g. template:define) are data-storage only.
                        const is_comptime_event = annotation_parser.hasPart(decl.annotations, "comptime");
                        const has_proc = self.eventHasProcHandler(&flow.inv().path);
                        if (!(is_comptime_event and has_proc and self.emit_mode == .comptime_only)) {
                            return;
                        }
                        // Fall through to emit as comptime_flowN
                    }
                    const is_transform = annotation_parser.hasPart(decl.annotations, "transform");
                    if (is_transform and !is_transformed) {
                        // [transform] events are handled by run_pass() - NOT emitted as comptime flows
                        // The transform handler receives invocation/program/allocator from run_pass
                        // BUT if inline_body or preamble_code is set, the transform already ran and produced code!
                        return;
                    }

                    // A transform that RAN and produced NOTHING erased itself, and
                    // must emit nothing. `is_transformed` is true here on the
                    // strength of `@pass_ran` alone — that marker says the pass
                    // visited the flow, not that it left code behind — so without
                    // it this falls through and emits a runtime call to a
                    // compile-time-only handler.
                    //
                    // Only reachable from a flow inside an IMPORTED module: in the
                    // entry file an erased flow is dropped from the item list
                    // before emission, so it never arrives here. `std/vendor:
                    // bindings` is the first transform to erase itself from inside
                    // a module, which is why the shape had never been exercised —
                    // every other module-declared transform produces a body.
                    // Pinned by 115_047.
                    // RUNTIME OUTPUT ONLY. A transform can produce its result by
                    // routes other than an inline body or a preamble, and the
                    // comptime/backend output is where those results legitimately
                    // live — orisha's static router is one, and skipping it there
                    // renamed a binding in the emitted backend and broke
                    // 350_010/350_013. "Produced no body" is not "produced
                    // nothing"; it is only sufficient to say the RUNTIME must not
                    // carry a call to a compile-time handler.
                    if (is_transform and is_transformed and
                        self.emit_mode == .runtime_only and
                        flow.inline_body == null and flow.preamble_code == null)
                    {
                        return;
                    }
                }

                if (invokes_comptime_event and !is_transformed) {
                    // This flow invokes a comptime event (marked [comptime] or with comptime params)
                    // Comptime flows: skip in runtime_only mode, emit in comptime_only mode
                    // BUT if is_transformed, the transform already ran - treat as runtime
                    if (self.emit_mode == .runtime_only) {
                        return; // Skip comptime flows in runtime mode
                    }
                    // Interpreter-owned flows are consumed by the Stage-C
                    // fold-comptime pass: foldable flows leave runtime-
                    // effectful residue that cannot compile as a
                    // comptime_flowN body; walkable flows and walker-entered
                    // subflow DEFINITIONS would double-run if emitted (a
                    // definition called standalone by comptime_main is the
                    // infinite-countdown failure shape).
                    // MUST stay in sync with the comptime_main call loop (Phase 2).
                    if (comptime_eval.flowIsInterpreterOwned(self.all_items, &flow)) {
                        return;
                    }
                    // Fall through to emit as comptime_flowN() in .comptime_only mode
                    // Skip normal filtering - comptime flows are already filtered by mode
                } else if (!is_transformed) {
                    // Normal filtering for flows without comptime params (and not transformed)
                    if (shouldFilter(&[_][]const u8{}, module_annotations, flow.module, self.emit_mode)) {
                        return;
                    }
                }
                // If is_transformed is true, always fall through to emit the flow

                // Check if this is a meta-event flow (koru:start or koru:end)
                const is_koru_start = flow.inv().path.module_qualifier != null and
                    std.mem.eql(u8, flow.inv().path.module_qualifier.?, "koru") and
                    flow.inv().path.segments.len == 1 and
                    std.mem.eql(u8, flow.inv().path.segments[0], "start");

                const is_koru_end = flow.inv().path.module_qualifier != null and
                    std.mem.eql(u8, flow.inv().path.module_qualifier.?, "koru") and
                    flow.inv().path.segments.len == 1 and
                    std.mem.eql(u8, flow.inv().path.segments[0], "end");

                // Detect if this comptime event returns a program (for comptime program return)
                var comptime_returns_program = false;
                var comptime_program_branch: []const u8 = "";
                if (invokes_comptime_event and self.emit_mode == .comptime_only) {
                    const ct_event_decl = self.findEventDeclInItems(self.all_items, &flow.inv().path);
                    if (ct_event_decl) |ct_decl| {
                        for (ct_decl.branches) |branch| {
                            for (branch.payload.fields) |field| {
                                if (std.mem.eql(u8, field.name, "program")) {
                                    comptime_returns_program = true;
                                    comptime_program_branch = branch.name;
                                    break;
                                }
                            }
                            if (comptime_returns_program) break;
                        }
                    }
                }

                // `[declaration]` keyword templates (e.g. `const`) emit names into
                // the ENCLOSING scope, not a statement into a function body. Splice
                // the rendered decls directly as container members — no `flowN()`
                // wrapper, no main() call (it declares, it doesn't execute) — so
                // sibling flows resolve the names via Zig container-scope lookup.
                // Skipped here AND in the main-call loop (like impl_of flows), so
                // flow numbering stays in sync. The body carries no splice markers
                // (a declaration has no effects/continuations), so it emits verbatim.
                if (event_decl) |decl| {
                    if (annotation_parser.hasPart(decl.annotations, "declaration") and flow.inline_body != null) {
                        try self.code_emitter.writeIndent();
                        try self.code_emitter.write(flow.inline_body.?);
                        try self.code_emitter.write("\n");
                        return;
                    }
                }

                // Emit source marker for flow
                if (flow.location.line > 0) {
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("// >>> FLOW: ");
                    try self.code_emitter.write(flow.location.file);
                    try self.code_emitter.write(":");
                    var flow_line_buf: [32]u8 = undefined;
                    const flow_line_str = try std.fmt.bufPrint(&flow_line_buf, "{}", .{flow.location.line});
                    try self.code_emitter.write(flow_line_str);
                    try self.code_emitter.write("  ~");
                    if (flow.inv().path.module_qualifier) |mq| {
                        try self.code_emitter.write(mq);
                        try self.code_emitter.write(":");
                    }
                    for (flow.inv().path.segments, 0..) |seg, idx| {
                        if (idx > 0) try self.code_emitter.write(".");
                        try writeMangledSegment(self.code_emitter, seg);
                    }
                    try self.code_emitter.write("()\n");
                }

                // Emit flow function with appropriate name
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("pub fn ");

                if (is_koru_start) {
                    try self.code_emitter.write("koru_start_flow");
                    self.koru_start_flow_name = "koru_start_flow";
                } else if (is_koru_end) {
                    try self.code_emitter.write("koru_end_flow");
                    self.koru_end_flow_name = "koru_end_flow";
                } else {
                    // Emit comptime_ prefix in .comptime_only mode for comptime flows
                    if (invokes_comptime_event and self.emit_mode == .comptime_only) {
                        try self.code_emitter.write("comptime_flow");
                        // Record module comptime flows for comptime_main generation
                        if (self.current_module_prefix) |mod_prefix| {
                            var call_buf: std.ArrayList(u8) = .empty;
                            try call_buf.appendSlice(self.allocator, mod_prefix);
                            try call_buf.appendSlice(self.allocator, ".comptime_flow");
                            var flow_num_buf: [32]u8 = undefined;
                            const flow_num_str = try std.fmt.bufPrint(&flow_num_buf, "{}", .{self.flow_counter});
                            try call_buf.appendSlice(self.allocator, flow_num_str);
                            const call_str = try call_buf.toOwnedSlice(self.allocator);
                            try self.module_comptime_flows.append(self.allocator, .{
                                .call_path = call_str,
                                .returns_program = comptime_returns_program,
                            });
                        }
                    } else {
                        try self.code_emitter.write("flow");
                        // Record runtime library module flows so main() can call them.
                        // Skip if this module is the main module re-emitted via a circular import:
                        // e.g., main = "input.kz", library module = "app.input" → skip to avoid duplicate calls.
                        if (self.current_module_prefix) |mod_prefix| {
                            const is_main_reimport = if (self.main_module_name) |mmn|
                                if (self.current_module_name) |cmn| blk: {
                                    const last_seg = if (std.mem.lastIndexOf(u8, cmn, ".")) |pos| cmn[pos + 1 ..] else cmn;
                                    break :blk std.mem.eql(u8, last_seg, mmn);
                                } else false
                            else
                                false;

                            if (!is_main_reimport) {
                                var call_buf: std.ArrayList(u8) = .empty;
                                try call_buf.appendSlice(self.allocator, mod_prefix);
                                try call_buf.appendSlice(self.allocator, ".flow");
                                var flow_num_buf: [32]u8 = undefined;
                                const flow_num_str = try std.fmt.bufPrint(&flow_num_buf, "{}", .{self.flow_counter});
                                try call_buf.appendSlice(self.allocator, flow_num_str);
                                const call_str = try call_buf.toOwnedSlice(self.allocator);
                                // [teardown] flows are the module's END, not its
                                // init — appended last so they run after every
                                // user flow (store.new.kz); scheduling them
                                // ahead of the entry's flows runs disposal on
                                // an empty store and leaks (115_018).
                                if (annotation_parser.hasPart(flow.annotations, "teardown")) {
                                    try self.module_teardown_flows.append(self.allocator, call_str);
                                } else {
                                    try self.module_runtime_flows.append(self.allocator, call_str);
                                }
                            }
                        }
                    }
                    var num_buf: [32]u8 = undefined;
                    const num_str = try std.fmt.bufPrint(&num_buf, "{}", .{self.flow_counter});
                    try self.code_emitter.write(num_str);
                }

                // Comptime flows receive program and allocator for AST introspection
                if (invokes_comptime_event and self.emit_mode == .comptime_only) {
                    if (comptime_returns_program) {
                        try self.code_emitter.write("(program: *const __koru_ast.Program, allocator: __koru_std.mem.Allocator) *const __koru_ast.Program {\n");
                    } else {
                        try self.code_emitter.write("(program: *const __koru_ast.Program, allocator: __koru_std.mem.Allocator) void {\n");
                    }
                } else {
                    try self.code_emitter.write("() void {\n");
                }
                self.code_emitter.indent();

                // Comptime branch-quota bump: a top-level `~` chain lands in
                // this flowN/comptime_flow body, and a straight-line chain can
                // inline thousands of sequential handler calls — exceeding
                // Zig's default 1000-backwards-branches comptime quota during
                // inline expansion. Same wall and same mitigation as the
                // __koru_handler_impl prologue below. Comptime-only, no runtime
                // cost.
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("@setEvalBranchQuota(100_000_000);\n");

                // Suppress unused parameter warnings for comptime flows (using & works whether used or not)
                if (invokes_comptime_event and self.emit_mode == .comptime_only) {
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("_ = &program;\n");
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("_ = &allocator;\n");
                }

                // Create emission context for this flow
                // NOTE: ast_items uses all_items (full AST) for event declaration lookup (needed for loops)
                // while items_to_search is used for scoped implementation search
                var ctx = emitter.EmissionContext{
                    .allocator = self.allocator,
                    .ast_items = self.all_items,
                    .is_sync = true, // Top-level flows are synchronous
                    .tap_registry = self.tap_registry,
                    .type_registry = self.type_registry,
                    .main_module_name = self.main_module_name,
                    .emit_mode = self.emit_mode,
                    .module_annotations = module_annotations,
                    // For program-returning comptime flows with no continuations,
                    // capture result in a named variable instead of discarding
                    .comptime_result_binding = if (comptime_returns_program) "__koru_result_0" else null,
                };

                // Emit the flow body (invocation + continuations)
                try emitter.emitFlow(self.code_emitter, &ctx, &flow);

                // Comptime program return: extract program from handler result
                if (comptime_returns_program and comptime_program_branch.len > 0) {
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("return __koru_result_0.");
                    try self.code_emitter.write(comptime_program_branch);
                    try self.code_emitter.write(".program;\n");
                }

                self.code_emitter.dedent();
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("}\n");

                // Only increment flow_counter for non-meta-event flows
                if (!is_koru_start and !is_koru_end) {
                    self.flow_counter += 1;
                }
            },
            .proc_decl => {
                // Procs are handled inside event emission - skip here
            },
            .event_tap => {
                // Taps are handled implicitly during event emission - skip here
            },
            .module_decl => |*module| {
                _ = module;
                // Modules are emitted separately via emitModuleHierarchy()
            },
            .label_decl => {
                // Labels are handled inside flow emission - skip here
            },
            .immediate_impl => {
                // Immediate impls are handled inside event emission - skip here
            },
            .import_decl => {
                // Imports are handled elsewhere - skip here
            },
            .parse_error => {
                // Skip parse_error nodes - they cannot be emitted
                // These exist for IDE tooling in interactive mode
                // Use Program.hasParseErrors() to check before compilation
            },

            // IR nodes (created by optimizer - emit as optimized code!)
            .native_loop => |*loop_ir| {
                // NativeLoop IR: Emit as a function (like Flows)
                // This is a Flow that was optimized to a native loop
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("pub fn ");
                try self.code_emitter.write("flow");
                var num_buf: [32]u8 = undefined;
                const num_str = try std.fmt.bufPrint(&num_buf, "{}", .{self.flow_counter});
                try self.code_emitter.write(num_str);
                try self.code_emitter.write("() void {\n");
                self.code_emitter.indent();

                // Emit variable declarations from original Flow
                // We need to declare accumulators and other mutable state
                if (loop_ir.optimized_from_flow) |original_flow| {
                    for (original_flow.inv().args) |arg| {
                        // Skip loop variable (handled by for-loop)
                        if (std.mem.eql(u8, arg.name, loop_ir.variable)) continue;
                        // Skip limit (handled by end_expr)
                        if (std.mem.eql(u8, arg.name, "limit")) continue;

                        // Emit variable declaration: var {name}: u64 = {value};
                        try self.code_emitter.writeIndent();
                        try self.code_emitter.write("var ");
                        try emitter.writeBranchName(self.code_emitter, arg.name);
                        try self.code_emitter.write(": u64 = ");
                        try self.code_emitter.write(arg.value);
                        try self.code_emitter.write(";\n");
                    }
                }

                // Emit the optimized for loop
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("// OPTIMIZED: Native loop from IR\n");
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("for (");
                try self.code_emitter.write(loop_ir.start_expr);
                try self.code_emitter.write("..");
                try self.code_emitter.write(loop_ir.end_expr);
                try self.code_emitter.write(") |");
                try self.code_emitter.write(loop_ir.variable);
                try self.code_emitter.write("| {\n");
                self.code_emitter.indent();
                try self.code_emitter.write(loop_ir.body_code);
                self.code_emitter.dedent();
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("}\n");

                // Emit exit continuation using proper continuation emission
                if (loop_ir.optimized_from_flow) |original_flow| {
                    // Find the exit continuation (dynamically determined by optimizer)
                    for (original_flow.body.continuations) |*cont| {
                        if (std.mem.eql(u8, cont.branch, loop_ir.exit_branch_name)) {
                            // If the exit continuation has an empty pipeline, skip emission
                            // (the loop just exits without any continuation code)
                            if (cont.node == null) {
                                break;
                            }

                            // Create binding for done branch payload using field values from IR
                            const binding_name = cont.binding orelse "d";

                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("const ");
                            try self.code_emitter.write(binding_name);
                            try self.code_emitter.write(" = .{");

                            // Use the field values captured in the NativeLoop IR
                            for (loop_ir.done_field_values, 0..) |field_value, idx| {
                                if (idx > 0) try self.code_emitter.write(",");
                                try self.code_emitter.write(" .");
                                try self.code_emitter.write(field_value.field_name);
                                try self.code_emitter.write(" = ");
                                try self.code_emitter.write(field_value.value_expr);
                            }

                            try self.code_emitter.write(" };\n");

                            // Create emission context for the continuation
                            var ctx = emitter.EmissionContext{
                                .allocator = self.allocator,
                                .ast_items = self.all_items,
                                .is_sync = true, // NativeLoop continuations are synchronous
                                .tap_registry = self.tap_registry,
                                .type_registry = self.type_registry,
                                .main_module_name = self.main_module_name,
                                .emit_mode = self.emit_mode,
                                .module_annotations = &[_][]const u8{}, // NativeLoop has no module annotations
                            };

                            // Emit continuation body (handles pipeline steps)
                            var result_counter: usize = 0;
                            try emitter.emitContinuationBody(self.code_emitter, &ctx, cont, &result_counter);
                            break;
                        }
                    }
                }

                self.code_emitter.dedent();
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("}\n");

                self.flow_counter += 1;
            },
            .fused_event => {
                // FusedEvent IR: Will be emitted as optimized event handler
                // TODO: Implement when fusion optimizer is active
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("// TODO: FusedEvent IR node\n");
            },
            .inlined_event => {
                // InlinedEvent IR: Inlined at callsites
                // TODO: Implement when inlining optimizer is active
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("// TODO: InlinedEvent IR node\n");
            },
            .inline_code => |ic| {
                // InlineCode IR: Template-generated code emitted verbatim at call site
                // This is the foundation for zero-overhead control flow (~if, ~for)
                // The emitter is DUMB - it just outputs what transforms tell it to
                try self.code_emitter.writeIndent();
                try self.code_emitter.write(ic.code);
                try self.code_emitter.write("\n");
            },
            .facet_decl => |*fd| {
                // FacetDecl emits no code — it renders its canonical comment
                // form into the output for debuggability. Write-only: the
                // node is the wire; nothing parses this text back.
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("// refine ");
                try self.code_emitter.write(fd.module);
                try self.code_emitter.write(":");
                try self.code_emitter.write(fd.name);
                if (fd.target) |t| {
                    try self.code_emitter.write("|");
                    try self.code_emitter.write(t);
                }
                try self.code_emitter.write(": ");
                for (fd.fields, 0..) |field, i| {
                    if (i > 0) try self.code_emitter.write(", ");
                    try self.code_emitter.write(field.name);
                    try self.code_emitter.write(": ");
                    try self.code_emitter.write(field.type);
                    if (field.eq) |b| {
                        const s = try std.fmt.allocPrint(self.allocator, " & =={d}", .{b.value});
                        defer self.allocator.free(s);
                        try self.code_emitter.write(s);
                    } else {
                        if (field.lo) |b| {
                            const s = try std.fmt.allocPrint(self.allocator, " & {s}{d}", .{ if (b.exclusive) ">" else ">=", b.value });
                            defer self.allocator.free(s);
                            try self.code_emitter.write(s);
                        }
                        if (field.hi) |b| {
                            const s = try std.fmt.allocPrint(self.allocator, " & {s}{d}", .{ if (b.exclusive) "<" else "<=", b.value });
                            defer self.allocator.free(s);
                            try self.code_emitter.write(s);
                        }
                    }
                }
                try self.code_emitter.write("\n");
            },
        }
    }

    /// Does this event declare the `reporter` machine parameter? Detected by
    /// NAME, the same way `ctx`/`program`/`allocator` are — a proc-transform's
    /// runtime Input is a fixed machine interface, so the event declaration is
    /// the only place the opt-in can be written.
    fn declaresReporter(event: *const ast.EventDecl) bool {
        for (event.input.fields) |f| {
            if (std.mem.eql(u8, f.name, "reporter")) return true;
        }
        return false;
    }

    /// Emit the tor struct for a tor implemented by a `~[transform]proc`.
    /// Input/Output are the MACHINE interface (the transform-stub ABI), not the
    /// event's user-surface declaration — the user surface is contract data for
    /// the checkers, never a runtime shape.
    fn emitTransformProcEventStruct(self: *VisitorEmitter, event: *const ast.EventDecl, tproc: *const ast.ProcDecl, all_items: []const ast.Item) !void {
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub const ");
        for (event.path.segments, 0..) |segment, idx| {
            if (idx > 0) try self.code_emitter.write("_");
            try writeMangledSegment(self.code_emitter, segment);
        }
        try self.code_emitter.write("_event = struct {\n");
        self.code_emitter.indent_level += 1;

        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub const Input = struct {\n");
        self.code_emitter.indent_level += 1;
        const machine_fields = [_][]const u8{
            "invocation: *const __koru_ast.Invocation,",
            "item: *const __koru_ast.Item,",
            "program: *const __koru_ast.Program,",
            "allocator: std.mem.Allocator,",
        };
        for (machine_fields) |field_line| {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write(field_line);
            try self.code_emitter.write("\n");
        }
        // `reporter` is the one machine parameter a proc-transform OPTS INTO:
        // the rest of this interface is fixed because every transform needs it,
        // but a diagnostic channel is only wanted by a transform that has
        // something to say. Declared on the event, exactly as a flow-implemented
        // transform declares it (220_027) — the convention here is a floor, not
        // a ceiling.
        const wants_reporter = declaresReporter(event);
        if (wants_reporter) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("reporter: *koru_std.koru_compiler.ErrorReporter,\n");
        }
        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("};\n");

        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub const Output = union(enum(u8)) {\n");
        self.code_emitter.indent_level += 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("transformed: __koru_ast.SiteResult,\n");
        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("};\n");

        try self.emitTransformProcHandler(tproc, "handler", wants_reporter);

        // VARIANT SIBLINGS. A transform's body runs at Stage C, so `|zig` is its
        // default (emitted above as the bare `handler`) and every other tag is an
        // alternate — the same axis main.zig's dispatcher uses when it writes the
        // `handler__<variant>` branches (`comptime_default_lang`, main.zig:2047).
        //
        // Emitting them HERE is the whole point: this function is an early-return
        // override for events implemented by a `~[transform]proc`, so the general
        // variant loop further down `emitEventDecl` never runs for them. Without
        // this, the dispatcher emitted `handler.handler__js(input)` against a
        // struct that had no such member and the backend failed to compile — and
        // it did so for EVERY `[transform]proc`-shaped transform, which is most of
        // the stdlib. `print.blk|js` worked only because its procs are plain
        // `~proc`, so they miss this override and reach the general path.
        const variant_procs = try emitter.findVariantProcsByPath(self.allocator, all_items, &event.path);
        defer self.allocator.free(variant_procs);
        for (variant_procs) |vproc| {
            const target = vproc.target orelse continue;
            if (emitter.proc_targets.isPrimary(target)) continue; // the default, already emitted
            const mangled = try emitter.mangleVariant(self.allocator, target);
            defer self.allocator.free(mangled);
            const handler_name = try std.fmt.allocPrint(self.allocator, "handler__{s}", .{mangled});
            defer self.allocator.free(handler_name);
            try self.emitTransformProcHandler(vproc, handler_name, wants_reporter);
        }

        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("};\n\n");
    }

    /// One handler function on a transform-proc tor struct: the machine-ABI
    /// bindings, the source marker, and the proc body. Shared by the default
    /// `handler` and every `handler__<variant>` sibling so the two cannot drift.
    fn emitTransformProcHandler(
        self: *VisitorEmitter,
        tproc: *const ast.ProcDecl,
        handler_name: []const u8,
        wants_reporter: bool,
    ) !void {
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub fn ");
        try self.code_emitter.write(handler_name);
        try self.code_emitter.write("(__koru_event_input: *const @This().Input) @This().Output {\n");
        self.code_emitter.indent_level += 1;
        const machine_params = [_][]const u8{ "invocation", "item", "program", "allocator" };
        for (machine_params) |param| {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("const ");
            try self.code_emitter.write(param);
            try self.code_emitter.write(" = __koru_event_input.");
            try self.code_emitter.write(param);
            try self.code_emitter.write(";\n");
        }
        if (wants_reporter) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("const reporter = __koru_event_input.reporter;\n");
        }
        for (machine_params) |param| {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &");
            try self.code_emitter.write(param);
            try self.code_emitter.write(";\n");
        }
        if (wants_reporter) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &reporter;\n");
        }
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("_ = &__koru_event_input;\n");

        // Source marker + proc body, same shape as the general proc path.
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("// >>> PROC: ");
        for (tproc.path.segments, 0..) |seg, idx| {
            if (idx > 0) try self.code_emitter.write(".");
            try writeMangledSegment(self.code_emitter, seg);
        }
        if (tproc.target) |t| {
            try self.code_emitter.write("|");
            try self.code_emitter.write(t);
        }
        if (tproc.location.line > 0) {
            try self.code_emitter.write("  [");
            try self.code_emitter.write(tproc.location.file);
            try self.code_emitter.write(":");
            var line_buf: [32]u8 = undefined;
            const line_str = try std.fmt.bufPrint(&line_buf, "{}", .{tproc.location.line});
            try self.code_emitter.write(line_str);
            try self.code_emitter.write("]");
        }
        try self.code_emitter.write("\n");
        // `$mod.` strips to bare here: the body is emitted inside its own
        // module namespace, where module decls are in lexical scope.
        const tproc_body = try emitter.rewriteModToBare(self.allocator, tproc.body.text);
        defer self.allocator.free(tproc_body);
        try self.code_emitter.write(tproc_body);
        try self.code_emitter.write("\n");

        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("}\n");
    }

    fn emitProcMutex(self: *VisitorEmitter, proc: *const ast.ProcDecl) !void {
        // Threaded-dirty procs take their lock on entry — the
        // local-static struct var gives a shared mutex with
        // function-scope naming (per-handler granularity for
        // the spike; lockset/module resolution is the next tier).
        // Recursive dirty procs are exempt: re-entering the
        // same non-recursive mutex mid-flight deadlocks (the
        // checker flags them is_threaded_recursive).
        if (needsProcMutex(proc.is_threaded_dirty, proc.is_threaded_recursive, proc.annotations)) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("const __koru_lockscope = struct { var m: @import(\"std\").Thread.Mutex = .{}; };\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("__koru_lockscope.m.lock();\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("defer __koru_lockscope.m.unlock();\n");
        }
    }

    /// Emit the implicit `__koru_event_input` bindings for a field list plus
    /// their `_ = &name` discards. `decl` is "var" at reentry sites (the
    /// shared bindings are reassigned per member / self-loop tail args) and
    /// "const" everywhere else. `skip` names fields already declared at
    /// module level — proc bodies rewrite those to `__koru_event_input.<f>`
    /// so rebinding them here would shadow the rewrite.
    fn emitInputBindings(
        self: *VisitorEmitter,
        fields: []const ast.Field,
        decl: []const u8,
        skip: ?[]const []const u8,
    ) !void {
        for (fields) |field| {
            if (skip != null and nameIsShadowed(field.name, skip.?)) continue;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write(decl);
            try self.code_emitter.write(" ");
            try emitter.writeBranchName(self.code_emitter, field.name);
            try self.code_emitter.write(" = __koru_event_input.");
            try emitter.writeBranchName(self.code_emitter, field.name);
            // Loop-state arrays are pointer-typed end-to-end (phase 2b final):
            // no writes in place exist — all updates are functional — so the
            // binding threads the pointer verbatim and the deref-materialize
            // ping-pong dies. Reentry stores pass pointers verbatim to match.
            if (false and std.mem.eql(u8, decl, "var") and field.type.len > 1 and field.type[0] == '[' and field.type[1] >= '0' and field.type[1] <= '9') {
                try self.code_emitter.write(".*");
            }
            try self.code_emitter.write(";\n");
        }
        for (fields) |field| {
            if (skip != null and nameIsShadowed(field.name, skip.?)) continue;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &");
            try emitter.writeBranchName(self.code_emitter, field.name);
            try self.code_emitter.write(";\n");
        }
    }

    /// Emit the handler body for a matched immediate_impl: implicit input
    /// bindings, then `return <value>;` (bare `-> T` return, no tag) or
    /// `return .{ .<branch> = <payload> };`. Used by both the cross-module
    /// override arm and the module-local immediate_impl match.
    fn emitImmediateImplBody(
        self: *VisitorEmitter,
        event: *const ast.EventDecl,
        bc: *const ast.BranchConstructor,
    ) !void {
        // Generate implicit input bindings for immediate impls
        try self.emitInputBindings(event.input.fields, "const", null);
        // If no input fields, suppress unused '__koru_event_input' parameter
        if (event.input.fields.len == 0) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &__koru_event_input;\n");
        }

        var value_ctx = emitter.EmissionContext{
            .allocator = self.allocator,
            .main_module_name = self.main_module_name,
            .impl_event_decl = event,
        };
        if (bc.is_bare_return) {
            // `-> T` bare return: `return <value>;`, no tag.
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("return ");
            if (bc.plain_value) |pv| {
                try emitter.emitBareReturnProduce(self.code_emitter, &value_ctx, pv, event.return_type);
            } else {
                try self.code_emitter.write("undefined");
            }
            try self.code_emitter.write(";\n");
            return;
        }

        try self.code_emitter.writeIndent();
        try self.code_emitter.write("return .{ .");
        try emitter.writeBranchName(self.code_emitter, bc.branch_name);
        try self.code_emitter.write(" = ");
        if (bc.plain_value) |pv| {
            const trimmed = std.mem.trim(u8, pv, " \t");
            if (emitter.isKoruArrayLiteralValue(trimmed)) {
                if (self.findBranchField(event, bc.branch_name, null)) |field| {
                    try emitter.emitArrayLiteralForField(self.code_emitter, &value_ctx, field, pv);
                } else {
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                }
            } else {
                const __lvv = std.mem.trim(u8, pv, " \t");
                var __slv = __lvv.len > 0 and (__lvv[0] == '_' or std.ascii.isAlphabetic(__lvv[0]));
                if (__slv) {
                    for (__lvv) |__ch| {
                        if (!std.ascii.isAlphanumeric(__ch) and __ch != '_' and __ch != '.') {
                            __slv = false;
                            break;
                        }
                    }
                }
                if (__slv) {
                    try self.code_emitter.write("(if (@typeInfo(@TypeOf(");
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                    try self.code_emitter.write(")) == .pointer and @typeInfo(@typeInfo(@TypeOf(");
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                    try self.code_emitter.write(")).pointer.child) == .array) (");
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                    try self.code_emitter.write(") else __koru_adapt_produce(");
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                    try self.code_emitter.write("))");
                } else {
                    try emitter.emitValue(self.code_emitter, &value_ctx, pv);
                }
            }
        } else {
            try self.code_emitter.write(".{");
            for (bc.fields, 0..) |field, k| {
                if (k > 0) try self.code_emitter.write(", ");
                try self.code_emitter.write(" .");
                try emitter.writeBranchName(self.code_emitter, field.name);
                try self.code_emitter.write(" = ");
                const value = if (field.expression_str) |expr| expr else field.type;
                const trimmed = std.mem.trim(u8, value, " \t");
                if (emitter.isKoruArrayLiteralValue(trimmed)) {
                    if (self.findBranchField(event, bc.branch_name, field.name)) |branch_field| {
                        try emitter.emitArrayLiteralForField(self.code_emitter, &value_ctx, branch_field, value);
                    } else {
                        try emitter.emitValue(self.code_emitter, &value_ctx, value);
                    }
                } else {
                    try emitter.emitValue(self.code_emitter, &value_ctx, value);
                }
            }
            try self.code_emitter.write(" }");
        }
        try self.code_emitter.write(" };\n");
    }

    /// Emit a transform's `inline_body` as the handler result: `//@koru:
    /// inline_stmt` bodies emit dedented (or a compileError when the flow
    /// still has named continuations); everything else becomes
    /// `const result = <code>;` with `__KORU_INLINE__` lowered to a labeled
    /// block. Returns true when inline_stmt consumed the statement — the
    /// caller clears `head_bound_root` in that case.
    fn emitInlineBodyCode(
        self: *VisitorEmitter,
        flow: *const ast.Flow,
        inline_code_raw: []const u8,
    ) !bool {
        const inline_stmt_marker = "//@koru:inline_stmt\n";
        var inline_code = inline_code_raw;
        var is_inline_stmt = false;
        if (std.mem.indexOf(u8, inline_code, inline_stmt_marker)) |marker_idx| {
            is_inline_stmt = true;
            inline_code = inline_code[marker_idx + inline_stmt_marker.len ..];
        }

        if (is_inline_stmt) {
            const has_named_branches = blk: {
                for (flow.body.continuations) |cont| {
                    if (cont.branch.len > 0) break :blk true;
                }
                break :blk false;
            };
            if (has_named_branches) {
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("@compileError(\"inline_stmt cannot be used with named continuations\");\n");
            } else {
                try emitInlineStmtDedented(self.code_emitter, inline_code);
            }
            return true;
        }

        try self.code_emitter.writeIndent();
        try self.code_emitter.write("const __koru_result = ");
        var label_ctx = emitter.EmissionContext{ .allocator = self.allocator };
        try emitter.writeInlineCodeWithLabel(self.code_emitter, &label_ctx, inline_code);
        try self.code_emitter.write(";\n");
        return false;
    }

    /// The full handler emission ctx — ambient module state plus the
    /// self-loop, impl-tor, and bare-return flags derived from `event`.
    /// Sites handing a subflow body to emitInlineBodyNode or
    /// emitContinuationBody used to spell all thirteen fields inline.
    fn handlerEmissionContext(self: *VisitorEmitter, event: *const ast.EventDecl, is_self_loop: bool, self_loop_canonical: ?[]const u8) emitter.EmissionContext {
        return .{
            .allocator = self.allocator,
            .ast_items = self.all_items,
            .tap_registry = self.tap_registry,
            .type_registry = self.type_registry,
            .main_module_name = self.main_module_name,
            .current_source_event = null,
            .is_sync = true,
            .in_handler = true,
            .self_loop_active = is_self_loop,
            .self_loop_event_canonical = self_loop_canonical,
            .impl_event_decl = event,
            // Bare-return `-> T`: a produce arm inside transformed control
            // flow carries the tor's payload expression, so expression steps
            // must `return x;` not discard.
            .bare_return_active = event.return_type != null,
        };
    }

    /// Emit the body of a handler for an event `entry` that belongs to a
    /// mutual-tail-recursion `group`. Lowers the whole cycle into ONE labeled
    /// switch: shared `var` input bindings, `__koru_self_loop: switch` seeded
    /// to `entry`, whose arms are each member's inline subflow body. A
    /// tail-forward to member G inside any arm lowers (via
    /// `emitContinuationBody` under `ctx.mutual_group`) to `<reassign>;
    /// continue :__koru_self_loop .<G>;` — a direct threaded jump to G's arm,
    /// so the cross-handler recursion disappears entirely with NO dispatch
    /// state variable. The `>16-byte by-value Input` per-call cost and the
    /// stack growth are both gone; the loop constant-folds where the opaque
    /// recursive calls couldn't.
    fn emitMutualGroupHandler(
        self: *VisitorEmitter,
        entry: *const ast.EventDecl,
        group: *const emitter.MutualGroup,
        all_items: []const ast.Item,
    ) !void {
        // Debug marker naming the cycle.
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("// >>> MUTUAL-LOOP:");
        for (group.members) |m| {
            try self.code_emitter.write(" ");
            try self.code_emitter.write(m.tag);
        }
        try self.code_emitter.write("\n");

        if (group.frame) |frame_fields| {
            // Mixed-shape group: ONE `__koru_mutual_frame` struct holds the
            // union of member inputs; each arm rebinds its own fields from it
            // and reentries store into it (emitTailReargs' frame path). The
            // entry's own fields initialise from `__koru_event_input`; slots
            // only other members declare stay `undefined` until a hop writes
            // them — every hop writes its target's full field set.
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("const __koru_mutual_frame_T = struct {\n");
            self.code_emitter.indent_level += 1;
            for (frame_fields) |f| {
                try self.code_emitter.writeIndent();
                try emitter.writeBranchName(self.code_emitter, f.name);
                try self.code_emitter.write(": ");
                if (std.mem.eql(u8, f.type, "Program")) {
                    try self.code_emitter.write("*const __koru_ast.Program");
                } else {
                    if (f.type.len > 1 and f.type[0] == 91 and f.type[1] >= 48 and f.type[1] <= 57) {
                        try self.code_emitter.write("*const ");
                    }
                    try emitter.writeFieldType(self.code_emitter, f, self.main_module_name);
                }
                try self.code_emitter.write(",\n");
            }
            self.code_emitter.indent_level -= 1;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("};\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("var __koru_mutual_frame: __koru_mutual_frame_T = undefined;\n");
            for (entry.input.fields) |f| {
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("__koru_mutual_frame.");
                try emitter.writeBranchName(self.code_emitter, f.name);
                try self.code_emitter.write(" = __koru_event_input.");
                try emitter.writeBranchName(self.code_emitter, f.name);
                try self.code_emitter.write(";\n");
            }
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &__koru_event_input;\n");
        } else {
            // Shared `var` input bindings (mutated by the per-member reentries).
            try self.emitInputBindings(entry.input.fields, "var", null);
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &__koru_event_input;\n");
        }

        // Combined loop: a LABELED SWITCH seeded to THIS handler's own event.
        // `continue :__koru_self_loop .<G>` in an arm jumps DIRECTLY to G's arm
        // — no dispatch-state variable, no re-dispatch per step. The old
        // `var __koru_fn` + `while (true) switch (__koru_fn)` form cost ~1.38x
        // on the mutual kernel (A/B on emitted Zig, 23.6→17.1ms ≈ C's 18.0).
        const entry_canon = try emitter.buildCanonicalEventName(&entry.path, self.allocator, self.main_module_name);
        defer self.allocator.free(entry_canon);
        const entry_tag = group.tagFor(entry_canon) orelse return error.MutualEntryNotInGroup;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("__koru_self_loop: switch (@as(enum { ");
        for (group.members, 0..) |m, i| {
            if (i > 0) try self.code_emitter.write(", ");
            try self.code_emitter.write(m.tag);
        }
        try self.code_emitter.write(" }, .");
        try self.code_emitter.write(entry_tag);
        try self.code_emitter.write(")) {\n");
        self.code_emitter.indent_level += 1;

        for (group.members) |m| {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write(".");
            try self.code_emitter.write(m.tag);
            try self.code_emitter.write(" => {\n");
            self.code_emitter.indent_level += 1;

            // Mixed-shape arm entry: rebind THIS member's fields from the
            // shared frame. `const` — the frame is the mutable state; reentries
            // write it directly, so the copies never need assignment.
            if (group.frame != null) {
                for (m.event.input.fields) |f| {
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("const ");
                    try emitter.writeBranchName(self.code_emitter, f.name);
                    try self.code_emitter.write(" = __koru_mutual_frame.");
                    try emitter.writeBranchName(self.code_emitter, f.name);
                    try self.code_emitter.write(";\n");
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("_ = &");
                    try emitter.writeBranchName(self.code_emitter, f.name);
                    try self.code_emitter.write(";\n");
                }
            }

            // Emit this member's inline subflow body with the group in context,
            // so its tail-forwards lower to `__koru_fn = .<G>; ...; continue`.
            // Same inline-statement dispatch the normal handler path uses; the
            // shared `var` input bindings and the loop wrapper are already open.
            var arm_ctx = emitter.EmissionContext{
                .allocator = self.allocator,
                .ast_items = all_items,
                .tap_registry = self.tap_registry,
                .type_registry = self.type_registry,
                .main_module_name = self.main_module_name,
                .is_sync = true,
                .in_handler = true,
                .mutual_group = group,
                .impl_event_decl = m.event,
                .bare_return_active = m.event.return_type != null,
            };
            var arm_counter: usize = 0;
            if (m.flow.inline_body) |inline_code| {
                try emitter.emitInlineBodyNode(
                    self.code_emitter,
                    &arm_ctx,
                    inline_code,
                    m.flow.body.continuations,
                    &m.flow.inv().path,
                    &arm_counter,
                    m.flow.inv().return_binding,
                );
            } else {
                // Plain-flow member: emit the whole body — flow.body IS the
                // head continuation, so a hop at the head (`ps = psws(pos):
                // _ |> …`) fuses through the same emitContinuationBody
                // mutual check as nested hops.
                try emitter.emitContinuationBody(self.code_emitter, &arm_ctx, &m.flow.body, &arm_counter);
            }

            self.code_emitter.indent_level -= 1;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("},\n");
        }
        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("}\n");
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("unreachable;\n");
    }

    /// Emit the `// >>> SUBFLOW: file:line` source marker for a subflow impl.
    fn emitSubflowMarker(self: *VisitorEmitter, flow: *const ast.Flow) !void {
        if (flow.location.line == 0) return;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("// >>> SUBFLOW: ");
        try self.code_emitter.write(flow.location.file);
        try self.code_emitter.write(":");
        var sf_line_buf: [32]u8 = undefined;
        const sf_line_str = try std.fmt.bufPrint(&sf_line_buf, "{}", .{flow.location.line});
        try self.code_emitter.write(sf_line_str);
        try self.code_emitter.write("\n");
    }

    /// Yielding-branch comptime aliases — `const X = __H.X` plus a discard.
    /// Optional arms get a nullable-fn-ptr alias (comptime-known present/
    /// absent) so presence guards fold and the omitted case never forces
    /// `__H.X`. (400_146/147/148)
    fn emitYieldingBranchAliases(self: *VisitorEmitter, event: *const ast.EventDecl, has_effect: bool) !void {
        try emitter.emitYieldingBranchAliases(self.code_emitter, event, has_effect, self.main_module_name);
    }

    /// Emit a complete event declaration with Input, Output, and handler
    fn emitEventDecl(self: *VisitorEmitter, event: *const ast.EventDecl, all_items: []const ast.Item) !void {
        const eql = std.mem.eql;

        // Use scoped search by default (search within the module's own items)
        // This ensures test_lib.graphics:init finds the graphics module's implementation, not audio's
        const items_to_search = all_items;

        // TRANSFORM-PROC OVERRIDE: `~[transform]proc` on an ordinary event.
        // The event decl carries the USER surface (payload + branch contract —
        // contract branches may be raw-name classes like `*`, meaningless as a
        // Zig union). The generated handler uses the machine convention
        // instead: (invocation, item, program, allocator) → transformed:
        // SiteResult — the transform-stub ABI in run_pass()'s dispatch table.
        // The machine-ABI struct is the COMPTIME view of the event — in a
        // runtime_only emit the same event must lower its ordinary runtime
        // handler instead, or `output_emitted.zig` gets a struct whose Input
        // pulls compiler-only modules (`errors`, `log`).
        if (self.emit_mode != .runtime_only) {
            if (emitter.findTransformProc(items_to_search, event.path.segments)) |tproc| {
                try self.emitTransformProcEventStruct(event, tproc, items_to_search);
                return;
            }
        }

        // NOTE: Filtering already done in visitItem() via shouldFilter()
        // No need to re-check compiler annotations or comptime-only here

        // Write the tor struct header
        // Join all segments with underscores: ring.dequeue becomes ring_dequeue_event
        // Glob patterns (e.g., log.*) get mangled: log.* becomes log__star__event
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub const ");
        for (event.path.segments, 0..) |segment, idx| {
            if (idx > 0) {
                try self.code_emitter.write("_");
            }
            // Mangle glob wildcards: * -> _star_
            try writeMangledSegment(self.code_emitter, segment);
        }
        try self.code_emitter.write("_event = struct {\n");

        // Increase indent for event contents
        self.code_emitter.indent_level += 1;

        // Input struct
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("pub const Input = struct {\n");
        self.code_emitter.indent_level += 1;

        for (event.input.fields) |field| {
            // Machine-convention params are the transform/comptime ABI, never
            // user args — an ErrorReporter type on a runtime event would pull
            // koru_compiler (and `errors`) into the emitted program. The field
            // stays (handlers destructure it by name) but lowers to a dead
            // opaque slot calls leave null.
            if (self.emit_mode == .runtime_only and
                std.mem.eql(u8, field.name, "reporter") and
                std.mem.indexOf(u8, field.type, "ErrorReporter") != null)
            {
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("reporter: ?*anyopaque = null,\n");
                continue;
            }
            try self.code_emitter.writeIndent();
            try emitter.writeBranchName(self.code_emitter, field.name);
            try self.code_emitter.write(": ");
            if (field.is_file or field.is_embed_file) {
                try self.code_emitter.write("[]const u8");
            } else if (field.is_source) {
                if (std.mem.startsWith(u8, field.type, "?")) {
                    try self.code_emitter.write("?__koru_ast.Source = null"); // Optional source — blockless calls pass null (698_010)
                } else {
                    try self.code_emitter.write("__koru_ast.Source"); // Full Source struct with .text, .scope.bindings, .phantom_type
                }
            } else if (field.is_expression) {
                if (std.mem.startsWith(u8, field.type, "?")) {
                    try self.code_emitter.write("?[]const u8 = null"); // Optional expression, defaults to null
                } else {
                    try self.code_emitter.write("[]const u8"); // Expression captured as string literal
                }
            } else if (eql(u8, field.type, "Program")) {
                try self.code_emitter.write("*const __koru_ast.Program");
            } else {
                if (field.type.len > 1 and field.type[0] == 91 and field.type[1] >= 48 and field.type[1] <= 57) try self.code_emitter.write("*const ");
                try emitter.writeFieldType(self.code_emitter, field, self.main_module_name);
            }
            // The default used to ride into Zig inside `field.type` — now that
            // it is split off, it has to be written back deliberately.
            if (field.default) |d| {
                try self.code_emitter.write(" = ");
                // Fixed-array fields are `*const [N]T` — the array-literal
                // default needs `&` (comptime reference to a comptime array).
                if (field.type.len > 1 and field.type[0] == 91 and field.type[1] >= 48 and field.type[1] <= 57) {
                    try self.code_emitter.write("&");
                }
                try self.code_emitter.write(d);
            }
            try self.code_emitter.write(",\n");
        }

        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("};\n");

        // Partition branches: terminal `|` → Output union variants, effect
        // `!` → comptime handler-struct fns (effect operations). See
        // docs/EFFECT_BRANCHES.md for the lowering.
        var terminal_count: usize = 0;
        var has_effect: bool = false;
        for (event.branches) |b| {
            if (b.kind == .effect) {
                has_effect = true;
            } else {
                terminal_count += 1;
            }
        }

        // Output type — terminal branches only (bare `-> T` handled centrally)
        try self.code_emitter.writeIndent();
        if (try emitter.emitBareReturnOutput(self.code_emitter, event, self.main_module_name)) {
            // bare-return Output emitted centrally
        } else if (terminal_count == 0) {
            try self.code_emitter.write("pub const Output = void;\n");
        } else {
            try self.code_emitter.write(if (terminal_count <= 256) "pub const Output = union(enum(u8)) {\n" else "pub const Output = union(enum) {\n");
            self.code_emitter.indent_level += 1;

            for (event.branches) |branch| {
                if (branch.kind == .effect) continue;
                try self.code_emitter.writeIndent();
                try emitter.writeBranchName(self.code_emitter, branch.name);
                try self.code_emitter.write(": ");

                // Check if this branch uses a type reference instead of inline struct
                // Convention: single field named "__type_ref" means use the field's type directly
                if (branch.payload.fields.len == 1 and eql(u8, branch.payload.fields[0].name, "__type_ref")) {
                    // Emit just the type name, not a struct
                    try emitter.writeFieldType(self.code_emitter, branch.payload.fields[0], self.main_module_name);
                    try self.code_emitter.write(",\n");
                } else {
                    // Normal inline struct emission
                    try self.code_emitter.write("struct {\n");
                    self.code_emitter.indent_level += 1;

                    for (branch.payload.fields) |field| {
                        try self.code_emitter.writeIndent();
                        try emitter.writeBranchName(self.code_emitter, field.name);
                        try self.code_emitter.write(": ");
                        if (field.is_source) {
                            try self.code_emitter.write("__koru_ast.Source"); // Full Source struct for consistency
                        } else if (eql(u8, field.type, "Program")) {
                            try self.code_emitter.write("*const __koru_ast.Program");
                        } else {
                            // Output array fields are pointers: koru purity means
                            // sharing immutable arrays is always semantically safe;
                            // passthrough produce threads the pointer zero-copy.
                            if (field.type.len > 1 and field.type[0] == 91 and field.type[1] >= 48 and field.type[1] <= 57) try self.code_emitter.write("*const ");
                            try emitter.writeFieldType(self.code_emitter, field, self.main_module_name);
                        }
                        try self.code_emitter.write(",\n");
                    }

                    self.code_emitter.indent_level -= 1;
                    try self.code_emitter.writeIndent();
                    try self.code_emitter.write("},\n");
                }
            }

            self.code_emitter.indent_level -= 1;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("};\n");
        }

        // For abstract events, check if there's a cross-module override.
        // Flow-based impls: .flow with impl_of != null and isImpl() (cross-module)
        // Immediate impls: .immediate_impl with isImpl() (cross-module)
        var has_impl_override = false;
        if (event.hasAnnotation("abstract")) {
            // First check module-local items
            for (items_to_search) |item| {
                switch (item) {
                    .flow => |flow| {
                        if (flow.impl_of) |impl_path| {
                            if (flow.isImpl() and impl_path.segments.len == event.path.segments.len) {
                                var path_matches = true;
                                for (impl_path.segments, 0..) |seg, j| {
                                    if (!eql(u8, seg, event.path.segments[j])) {
                                        path_matches = false;
                                        break;
                                    }
                                }
                                if (path_matches) {
                                    has_impl_override = true;
                                    break;
                                }
                            }
                        }
                    },
                    .immediate_impl => |ii| {
                        if (ii.isImpl() and ii.event_path.segments.len == event.path.segments.len) {
                            var path_matches = true;
                            for (ii.event_path.segments, 0..) |seg, j| {
                                if (!eql(u8, seg, event.path.segments[j])) {
                                    path_matches = false;
                                    break;
                                }
                            }
                            if (path_matches) {
                                has_impl_override = true;
                                break;
                            }
                        }
                    },
                    else => {},
                }
            }
            // ALSO check top-level items AND IMPORTED MODULES for cross-module impls
            // Cross-module: flow.module != flow.impl_of.module_qualifier (or ii.module != ii.event_path.module_qualifier)
            if (!has_impl_override) {
                if (event.path.module_qualifier) |event_module| {
                    var override_sites = std.ArrayList(ast.ImplSite){};
                    defer override_sites.deinit(self.allocator);
                    try ast.collectImplSites(self.allocator, self.all_items, "", &override_sites);
                    for (override_sites.items) |site| {
                        // A module's own implementation of its own event is not a
                        // cross-module override, whatever the short-vs-dotted name
                        // check below reads. Entry top level (home "") is eligible.
                        if (site.home.len > 0 and eql(u8, site.home, event_module)) continue;
                        const top_item = site.item.*;
                        switch (top_item) {
                            .flow => |flow| {
                                if (flow.impl_of) |impl_path| {
                                    // Cross-module check: where it's defined != what it targets
                                    const is_cross_module = if (impl_path.module_qualifier) |impl_mq|
                                        !eql(u8, flow.module, impl_mq)
                                    else
                                        false;
                                    if (flow.isImpl() or is_cross_module) {
                                        if (impl_path.module_qualifier) |impl_module| {
                                            if (eql(u8, impl_module, event_module) and
                                                impl_path.segments.len == event.path.segments.len)
                                            {
                                                var path_matches = true;
                                                for (impl_path.segments, 0..) |seg, j| {
                                                    if (!eql(u8, seg, event.path.segments[j])) {
                                                        path_matches = false;
                                                        break;
                                                    }
                                                }
                                                if (path_matches) {
                                                    has_impl_override = true;
                                                    break;
                                                }
                                            }
                                        }
                                    }
                                }
                            },
                            .immediate_impl => |ii| {
                                // Cross-module check for immediate impls
                                const is_cross_module = if (ii.event_path.module_qualifier) |ii_mq|
                                    !eql(u8, ii.module, ii_mq)
                                else
                                    false;
                                if (ii.isImpl() or is_cross_module) {
                                    if (ii.event_path.module_qualifier) |ii_module| {
                                        if (eql(u8, ii_module, event_module) and
                                            ii.event_path.segments.len == event.path.segments.len)
                                        {
                                            var path_matches = true;
                                            for (ii.event_path.segments, 0..) |seg, j| {
                                                if (!eql(u8, seg, event.path.segments[j])) {
                                                    path_matches = false;
                                                    break;
                                                }
                                            }
                                            if (path_matches) {
                                                has_impl_override = true;
                                                break;
                                            }
                                        }
                                    }
                                }
                            },
                            else => {},
                        }
                    }
                }
            }
        }

        // For abstract events with impl override, first emit the default as _default_handler
        // This allows the impl to delegate to it (emitted BEFORE the main handler)
        // The default can be either a proc_decl (Zig body) or a flow with impl_of (non-cross-module flow body)
        if (has_impl_override) {
            var emitted_default_handler = false;

            // First try to find a proc_decl (Zig body default)
            // After resolve_abstract_impl, the default proc's path is renamed to <event>.default
            for (items_to_search) |item| {
                if (item == .proc_decl) {
                    const proc = item.proc_decl;
                    if (proc.path.segments.len == event.path.segments.len) {
                        var path_matches = true;
                        for (proc.path.segments, 0..) |seg, j| {
                            const event_seg = event.path.segments[j];
                            // Check if proc segment matches event segment OR event segment + ".default"
                            if (!eql(u8, seg, event_seg)) {
                                // Try matching with .default suffix
                                if (seg.len == event_seg.len + 8 and
                                    std.mem.startsWith(u8, seg, event_seg) and
                                    std.mem.endsWith(u8, seg, ".default"))
                                {
                                    // Matches with .default suffix
                                } else {
                                    path_matches = false;
                                    break;
                                }
                            }
                        }
                        if (path_matches) {
                            if (proc.target) |target| {
                                if (!eql(u8, target, self.lang) or !emitter.proc_targets.handlesZig(target)) continue;
                            }
                            // Emit the proc as _default_handler (before handler function)
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("fn _default_handler(__koru_event_input: *const @This().Input) @This().Output {\n");
                            self.code_emitter.indent_level += 1;

                            // Generate implicit input bindings
                            try self.emitInputBindings(event.input.fields, "const", null);
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("_ = &__koru_event_input;\n");

                            // Rewrite _ = field to _ = &field (see main handler comment)
                            var default_proc_body: []const u8 = proc.body.text;
                            for (event.input.fields) |field| {
                                const discard_old = try std.fmt.allocPrint(self.allocator, "_ = {s}", .{field.name});
                                const discard_new = try std.fmt.allocPrint(self.allocator, "_ = &{s}", .{field.name});
                                default_proc_body = try replaceIdentifier(self.allocator, default_proc_body, discard_old, discard_new);
                            }

                            var indent_buf: [64]u8 = undefined;
                            const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                            try self.code_emitter.emitReindentedText(default_proc_body, indent_str);
                            try self.code_emitter.write("\n");

                            self.code_emitter.indent_level -= 1;
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("}\n");
                            emitted_default_handler = true;
                            break;
                        }
                    }
                }
            }

            // If no proc found, look for a non-impl flow with impl_of (flow-based default)
            // This handles cases like ~coordinate = context_create(...) | ... (flow-based default)
            // After resolve_abstract_impl, the default flow's impl_of path is renamed to <event>.default
            if (!emitted_default_handler) {
                for (items_to_search) |item| {
                    if (item == .flow) {
                        const flow = item.flow;
                        if (flow.impl_of) |impl_path| {
                            // Only consider non-cross-module flows (default implementations, not overrides)
                            if (!flow.isImpl() and impl_path.segments.len == event.path.segments.len) {
                                var path_matches = true;
                                for (impl_path.segments, 0..) |seg, j| {
                                    const event_seg = event.path.segments[j];
                                    // Check if flow segment matches event segment OR event segment + ".default"
                                    if (!eql(u8, seg, event_seg)) {
                                        // Try matching with .default suffix
                                        if (seg.len == event_seg.len + 8 and
                                            std.mem.startsWith(u8, seg, event_seg) and
                                            std.mem.endsWith(u8, seg, ".default"))
                                        {
                                            // Matches with .default suffix
                                        } else {
                                            path_matches = false;
                                            break;
                                        }
                                    }
                                }
                                if (path_matches) {
                                    // Emit the flow as _default_handler
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("fn _default_handler(__koru_event_input: *const @This().Input) @This().Output {\n");
                                    self.code_emitter.indent_level += 1;

                                    // Generate implicit input bindings
                                    try self.emitInputBindings(event.input.fields, "const", null);
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("_ = &__koru_event_input;\n");

                                    // A statement-shaped transform body binds NOTHING —
                                    // the discard-guard below must not name a const that
                                    // was never emitted.
                                    var head_bound_root = true;

                                    // Generate the flow invocation and continuations
                                    if (flow.inline_body) |inline_code_raw| {
                                        // Transform set inline_body -- emit inline instead of handler call
                                        if (try self.emitInlineBodyCode(&flow, inline_code_raw)) {
                                            head_bound_root = false;
                                        }
                                    } else {
                                        try self.code_emitter.writeIndent();
                                        // The root invocation may carry a call-site
                                        // `: bind` (a bare-return chain head, e.g.
                                        // coordinate's default `context-create(...):
                                        // c0 |> frontend(ctx: c0)`) — the chain
                                        // steps reference the BIND name, so it must
                                        // be the const's name. Unbound roots keep
                                        // `result` (the branch-switch convention).
                                        try self.code_emitter.write("const ");
                                        try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                        try self.code_emitter.write(" = ");

                                        // Emit the event call
                                        try writeMangledHandlerPrefix(self.code_emitter, &flow.inv().path, self.main_module_name);
                                        try self.code_emitter.write("_event.handler(&.{");

                                        for (flow.inv().args, 0..) |arg, k| {
                                            if (k > 0) try self.code_emitter.write(", ");
                                            try self.code_emitter.write(" .");
                                            try emitter.writeBranchName(self.code_emitter, arg.name);
                                            try self.code_emitter.write(" = ");
                                            try self.code_emitter.write(arg.value);
                                        }
                                        try self.code_emitter.write(" });\n");
                                    }

                                    // A head with no continuations has no switch to
                                    // consume the root const — discard-guard it
                                    // (same hygiene as nested_result_N in arm
                                    // emission). Only when a const actually exists:
                                    // an inline-stmt head emitted raw statements and
                                    // bound no name.
                                    if (flow.body.continuations.len == 0 and head_bound_root) {
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write("_ = &");
                                        try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                        try self.code_emitter.write(";\n");
                                    }

                                    // Emit continuations
                                    var indent_buf: [64]u8 = undefined;
                                    const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                                    const source_event_name = try emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, self.main_module_name);
                                    const compiler_module_name = try codegen_utils.buildKoruModulePath(self.allocator, "std.compiler");
                                    defer self.allocator.free(compiler_module_name);
                                    // The other spelling of the same head bind — see
                                    // headLabelBindOnBareReturn.
                                    var compiler_rooted_conts: []const ast.Continuation = flow.body.continuations;
                                    if (headLabelBindOnBareReturn(&flow, items_to_search)) |label_bind| {
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write("const ");
                                        try emitter.writeBranchName(self.code_emitter, label_bind);
                                        try self.code_emitter.write(" = ");
                                        try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                        try self.code_emitter.write(";\n");
                                        compiler_rooted_conts = try voidifyHeadLabel(self.allocator, flow.body.continuations);
                                    }
                                    try emitter.emitSubflowContinuationsRooted(self.code_emitter, compiler_rooted_conts, 0, indent_str, items_to_search, self.tap_registry, self.type_registry, self.main_module_name, source_event_name, compiler_module_name, event.return_type != null, event, defaultHandlerRootBind(flow.inv()), null, self.all_items);

                                    self.code_emitter.indent_level -= 1;
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("}\n");
                                    emitted_default_handler = true;
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }

        // FLAT-CONTINUATION SEGMENTS: when this tor's impl flow is
        // flat-eligible (chained non-tail self-calls over lane scalars — see
        // emitter_helpers.flowIsFlatEligible), emit the continuation segments
        // as struct members BEFORE the handler: the handler body below then
        // lowers to a sentinel push + an eval-segment call, and the whole
        // recursion runs as @call(.always_tail) segment chains. Emitted before
        // the impl search runs — if a different impl wins, the segments are
        // dead decls Zig never analyzes.
        var flat_flow: ?*const ast.Flow = null;
        var flat_canonical: ?[]const u8 = null;
        defer if (flat_canonical) |c| self.allocator.free(c);
        if (!has_effect) {
            if (emitter.findFlatImplFlow(items_to_search, event)) |fflow| {
                var flat_probe_ctx = emitter.EmissionContext{
                    .allocator = self.allocator,
                    .main_module_name = self.main_module_name,
                };
                if (emitter.buildCanonicalEventName(&event.path, self.allocator, self.main_module_name) catch null) |c| {
                    if (emitter.flowIsFlatEligible(event, fflow, c, &flat_probe_ctx)) {
                        flat_flow = fflow;
                        flat_canonical = c;
                    } else {
                        self.allocator.free(c);
                    }
                }
            }
        }
        if (flat_flow) |fflow| {
            var flat_seg_ctx = emitter.EmissionContext{
                .allocator = self.allocator,
                .ast_items = self.all_items,
                .tap_registry = self.tap_registry,
                .type_registry = self.type_registry,
                .main_module_name = self.main_module_name,
                .is_sync = true,
                .in_handler = true,
                .impl_event_decl = event,
                .bare_return_active = true,
            };
            try emitter.emitFlatSegments(self.code_emitter, &flat_seg_ctx, event, fflow, flat_canonical.?);
        }

        // Worklist lowering: a proven-pure self-recursive tor whose
        // `[parallel]` calls are all self-calls gets a `__wl` deque inside
        // its tor struct; marked self-calls (lowered lazily in
        // emitInvocation via wlEventImplQualified — same predicate, same
        // items) push {Input,*Output,done} items onto it. Emitted before the
        // handler; unreferenced `__wl` decls are lazily analyzed away, so a
        // qualification/emission mismatch can only ever leave a dead decl.
        const wl_qualified = blk: {
            if (has_effect) break :blk false;
            var wl_probe_ctx = emitter.EmissionContext{
                .allocator = self.allocator,
                .ast_items = self.all_items,
                .main_module_name = self.main_module_name,
            };
            const f = emitter.wlFindEmittedFlow(self.all_items, event) orelse break :blk false;
            break :blk emitter.flowQualifiesForWorklist(&wl_probe_ctx, event, f, self.all_items);
        };
        if (wl_qualified) {
            var wl_emit_ctx = emitter.EmissionContext{
                .allocator = self.allocator,
                .ast_items = self.all_items,
                .main_module_name = self.main_module_name,
            };
            try emitter.emitWorklistStruct(self.code_emitter, &wl_emit_ctx, event);
        }

        // Handler function — `comptime __H: type` when the tor has any
        // effect `!` branches. Inside the body we'll alias each `H.NAME`
        // back to the bare identifier so the proc body reads naturally.
        // A word-ABI value tor lowers to an `inline` public shim over a
        // register-param private impl: Zig `inline` + SROA collapse every
        // `.handler(&.{…})` call site (emitter, store-text, user `|zig`, dynamic
        // dispatch) to a direct register-passing call, so a pointer-carrying
        // Input stops round-tripping through memory on every recursive call.
        // The impl reconstructs Input locally, leaving the body emission below
        // unchanged.
        const use_word_shim = !has_effect and emitter.isWordAbiValueFields(event.input.fields);
        try self.code_emitter.writeIndent();
        if (has_effect) {
            try self.code_emitter.write("pub fn handler(__koru_event_input: *const @This().Input, comptime __H: type) @This().Output {\n");
        } else if (use_word_shim) {
            try self.code_emitter.write("pub inline fn handler(__koru_event_input: *const @This().Input) @This().Output {\n");
            self.code_emitter.indent_level += 1;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("return __koru_handler_impl(");
            for (event.input.fields, 0..) |field, i| {
                if (i > 0) try self.code_emitter.write(", ");
                try self.code_emitter.write("__koru_event_input.");
                try emitter.writeBranchName(self.code_emitter, field.name);
            }
            try self.code_emitter.write(");\n");
            self.code_emitter.indent_level -= 1;
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("}\n");
            try self.code_emitter.writeIndent();
            if (emitter.inlineWordForwarder(all_items, event)) try self.code_emitter.write("inline ");
            try self.code_emitter.write("fn __koru_handler_impl(");
            for (event.input.fields, 0..) |field, i| {
                if (i > 0) try self.code_emitter.write(", ");
                var pbuf: [24]u8 = undefined;
                try self.code_emitter.write(try std.fmt.bufPrint(&pbuf, "__koru_p_{d}: ", .{i}));
                try emitter.writeFieldType(self.code_emitter, field, self.main_module_name);
            }
            try self.code_emitter.write(") @This().Output {\n");
        } else {
            try self.code_emitter.write("pub fn handler(__koru_event_input: *const @This().Input) @This().Output {\n");
        }
        self.code_emitter.indent_level += 1;

        // Comptime branch-quota bump: a straight-line flow (e.g. a generated
        // renderer) can inline thousands of sequential handler calls in a
        // single body, which exceeds Zig's default 1000-backwards-branches
        // comptime quota during inline expansion. Comptime-only, no runtime cost.
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("@setEvalBranchQuota(100_000_000);\n");

        // Word-ABI impl reconstructs Input from the register params so the body
        // below reads identically (SROA elides the local aggregate).
        if (use_word_shim) {
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("const __koru_event_input: @This().Input = .{ ");
            for (event.input.fields, 0..) |field, i| {
                if (i > 0) try self.code_emitter.write(", ");
                try self.code_emitter.write(".");
                try emitter.writeBranchName(self.code_emitter, field.name);
                var pbuf: [24]u8 = undefined;
                try self.code_emitter.write(try std.fmt.bufPrint(&pbuf, " = __koru_p_{d}", .{i}));
            }
            try self.code_emitter.write(" };\n");
        }

        // Yielding-branch comptime aliases — must come before any user body code.
        try self.emitYieldingBranchAliases(event, has_effect);

        // Find implementation
        var found_impl = false;
        log.debug("  [emitEventDecl] Searching for implementation of event: ", .{});
        for (event.path.segments) |seg| {
            log.debug("{s}.", .{seg});
        }
        log.debug(" in {} items\n", .{items_to_search.len});

        // MUTUAL-TAIL-RECURSION GROUP: if this event and a cycle of sibling
        // events tail-forward to each other (`is-even`↔`is-odd`), lower the
        // whole cycle into ONE combined `while (true) switch (__koru_fn) {...}`
        // dispatch loop — the mutual generalization of the self-tail-loop
        // lowering. Detection is conservative (uniform input shape, clean cycle,
        // lowerable inline subflow bodies); a miss falls through to ordinary
        // call-based emission below. Effect-bearing events keep their handler
        // signature and are left on the normal path.
        if (!has_effect) {
            if (try emitter.detectMutualGroup(event, items_to_search, self.allocator, self.main_module_name)) |group_val| {
                var group = group_val;
                defer group.deinit(self.allocator);
                try self.emitMutualGroupHandler(event, &group, items_to_search);
                found_impl = true;
            }
        }

        // FIRST: Check top-level items for cross-module overrides (e.g., ~std.compiler:coordinate = ...)
        // This ensures user-defined overrides take precedence over module-internal implementations
        // Flow-based impls: .flow with impl_of != null
        // Immediate impls: .immediate_impl
        if (has_impl_override) {
            if (event.path.module_qualifier) |event_module| {
                var override_sites = std.ArrayList(ast.ImplSite){};
                defer override_sites.deinit(self.allocator);
                try ast.collectImplSites(self.allocator, self.all_items, "", &override_sites);
                for (override_sites.items) |site| {
                    // The abstract's own module's implementation is emitted by the
                    // module-local search below — never as a cross-module override.
                    // Entry top level (home "") is always eligible.
                    if (site.home.len > 0 and eql(u8, site.home, event_module)) continue;
                    const top_item = site.item.*;
                    switch (top_item) {
                        .immediate_impl => |ii| {
                            // Cross-module check for immediate impls
                            const is_cross_module = if (ii.event_path.module_qualifier) |ii_mq|
                                !eql(u8, ii.module, ii_mq)
                            else
                                false;
                            if (is_cross_module or ii.isImpl()) {
                                if (ii.event_path.module_qualifier) |ii_module| {
                                    if (eql(u8, ii_module, event_module) and
                                        ii.event_path.segments.len == event.path.segments.len)
                                    {
                                        var matches = true;
                                        for (ii.event_path.segments, 0..) |seg, j| {
                                            if (!eql(u8, seg, event.path.segments[j])) {
                                                matches = false;
                                                break;
                                            }
                                        }
                                        if (matches) {
                                            const bc = &ii.value;
                                            log.debug("  [emitEventDecl] Found cross-module immediate override for {s}:{s}\n", .{ event_module, event.path.segments[0] });
                                            try self.emitImmediateImplBody(event, bc);
                                            found_impl = true;
                                            if (bc.is_bare_return) break;
                                        }
                                    }
                                }
                            }
                        },
                        .flow => |flow| {
                            if (flow.impl_of) |impl_path| {
                                // Cross-module check for flow-based impls
                                const is_cross_module = if (impl_path.module_qualifier) |impl_mq|
                                    !eql(u8, flow.module, impl_mq)
                                else
                                    false;
                                if (is_cross_module or flow.isImpl()) {
                                    if (impl_path.module_qualifier) |impl_module| {
                                        if (eql(u8, impl_module, event_module) and
                                            impl_path.segments.len == event.path.segments.len)
                                        {
                                            var matches = true;
                                            for (impl_path.segments, 0..) |seg, j| {
                                                if (!eql(u8, seg, event.path.segments[j])) {
                                                    matches = false;
                                                    break;
                                                }
                                            }
                                            if (matches) {
                                                log.debug("  [emitEventDecl] Found cross-module flow override for {s}:{s}\n", .{ event_module, event.path.segments[0] });
                                                // Cross-module override with flow body (delegation pattern)
                                                // Generate implicit input bindings
                                                try self.emitInputBindings(event.input.fields, "const", null);
                                                try self.code_emitter.writeIndent();
                                                try self.code_emitter.write("_ = &__koru_event_input;\n");

                                                // A statement-shaped transform body binds
                                                // NOTHING — the discard-guard below must not
                                                // name a const that was never emitted.
                                                var head_bound_root = true;

                                                // Effect-branches partition — the same dance the
                                                // module-local impl path and emitFlow do. A
                                                // cross-module claim whose head calls a tor
                                                // declaring `!` branches (`orisha/pump:ws-closed =
                                                // cable:dropped(fd) ! gone-room …`) must fold the
                                                // `!` continuations into a synthesized Handlers
                                                // struct passed as the comptime second arg; only
                                                // `|` arms drive the result switch. Without this
                                                // the arm lands in the switch (a variant Output
                                                // does not carry) and the call goes out missing
                                                // __H entirely.
                                                const xm_invoked_event = self.findEventDeclInItems(self.all_items, &flow.inv().path);
                                                var xm_effect_conts: std.ArrayList(ast.Continuation) = .empty;
                                                defer xm_effect_conts.deinit(self.allocator);
                                                var xm_terminal_conts: std.ArrayList(ast.Continuation) = .empty;
                                                defer xm_terminal_conts.deinit(self.allocator);
                                                var xm_handlers_name: ?[]const u8 = null;
                                                defer if (xm_handlers_name) |h| self.allocator.free(h);
                                                if (xm_invoked_event) |xm_ed| {
                                                    var xm_has_effect = false;
                                                    for (xm_ed.branches) |b| {
                                                        if (b.kind == .effect) {
                                                            xm_has_effect = true;
                                                            break;
                                                        }
                                                    }
                                                    if (xm_has_effect) {
                                                        for (flow.body.continuations) |c| {
                                                            if (c.kind == .effect) {
                                                                try xm_effect_conts.append(self.allocator, c);
                                                            } else {
                                                                try xm_terminal_conts.append(self.allocator, c);
                                                            }
                                                        }
                                                        const hname = try std.fmt.allocPrint(self.allocator, "Handlers_xm_{d}", .{self.handlers_xm_counter});
                                                        self.handlers_xm_counter += 1;
                                                        xm_handlers_name = hname;
                                                        var xm_ctx = emitter.EmissionContext{
                                                            .allocator = self.allocator,
                                                            .ast_items = self.all_items,
                                                            .program_items = self.all_items,
                                                            .tap_registry = self.tap_registry,
                                                            .type_registry = self.type_registry,
                                                            .main_module_name = self.main_module_name,
                                                            .is_sync = true,
                                                            .in_handler = true,
                                                            .impl_event_decl = event,
                                                        };
                                                        try emitter.emitHandlersStruct(self.code_emitter, &xm_ctx, hname, xm_effect_conts.items, xm_ed);
                                                    }
                                                }

                                                // Generate the invocation (or inline_body if transform set it)
                                                if (flow.inline_body) |inline_code_raw| {
                                                    // Transform set inline_body -- emit inline instead of handler call
                                                    if (try self.emitInlineBodyCode(&flow, inline_code_raw)) {
                                                        head_bound_root = false;
                                                    }
                                                } else {
                                                    try self.code_emitter.writeIndent();
                                                    // Root `: bind` names the const (bare-return
                                                    // chain head) — see defaultHandlerRootBind.
                                                    try self.code_emitter.write("const ");
                                                    try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                                    try self.code_emitter.write(" = ");

                                                    // Check if this is a self-call (delegating to default)
                                                    const is_self_call = blk: {
                                                        // For cross-module impl, self-call means calling the same event
                                                        if (flow.inv().path.module_qualifier) |inv_mq| {
                                                            if (eql(u8, inv_mq, event_module) and
                                                                flow.inv().path.segments.len == event.path.segments.len)
                                                            {
                                                                var segs_match = true;
                                                                for (flow.inv().path.segments, 0..) |seg, j| {
                                                                    if (!eql(u8, seg, event.path.segments[j])) {
                                                                        segs_match = false;
                                                                        break;
                                                                    }
                                                                }
                                                                if (segs_match) break :blk true;
                                                            }
                                                        }
                                                        break :blk false;
                                                    };

                                                    if (is_self_call) {
                                                        try self.code_emitter.write("_default_handler(&.{");
                                                    } else {
                                                        try writeMangledHandlerPrefix(self.code_emitter, &flow.inv().path, self.main_module_name);
                                                        try self.code_emitter.write("_event.handler(&.{");
                                                    }

                                                    // Write arguments. An impl body's
                                                    // self-call head carries args=[] by
                                                    // design — its inputs arrive as
                                                    // `__koru_event_input` locals named
                                                    // after the decl fields, so the
                                                    // handler arg-object is synthesized
                                                    // field-by-field (toolchain-gaps 16).
                                                    if (is_self_call and flow.inv().args.len == 0) {
                                                        for (event.input.fields, 0..) |field, k| {
                                                            if (k > 0) try self.code_emitter.write(", ");
                                                            try self.code_emitter.write(" .");
                                                            try emitter.writeBranchName(self.code_emitter, field.name);
                                                            try self.code_emitter.write(" = ");
                                                            try self.code_emitter.write(field.name);
                                                        }
                                                    } else {
                                                    for (flow.inv().args, 0..) |arg, k| {
                                                        if (k > 0) try self.code_emitter.write(", ");
                                                        try self.code_emitter.write(" .");
                                                        try emitter.writeBranchName(self.code_emitter, arg.name);
                                                        try self.code_emitter.write(" = ");
                                                        try self.code_emitter.write(arg.value);
                                                    }
                                                    }
                                                    if (xm_handlers_name) |hname| {
                                                        try self.code_emitter.write(" }, ");
                                                        try self.code_emitter.write(hname);
                                                        try self.code_emitter.write(");\n");
                                                    } else {
                                                        try self.code_emitter.write(" });\n");
                                                    }
                                                }

                                                // A head with no continuations has no switch to
                                                // consume the root const — discard-guard it.
                                                // Only when a const actually exists: an
                                                // inline-stmt head bound no name.
                                                if ((if (xm_handlers_name != null) xm_terminal_conts.items.len == 0 else flow.body.continuations.len == 0) and head_bound_root) {
                                                    try self.code_emitter.writeIndent();
                                                    try self.code_emitter.write("_ = &");
                                                    try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                                    try self.code_emitter.write(";\n");
                                                }

                                                // Generate switch on result with continuations
                                                var indent_buf: [64]u8 = undefined;
                                                const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                                                // Emit source marker for subflow impl
                                                try self.emitSubflowMarker(&flow);

                                                const source_event_name = try emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, self.main_module_name);
                                                // Terminal arms only when a Handlers struct took the
                                                // effect arms — a switch prong for `! gone-room` would
                                                // name a branch Output does not carry.
                                                var rooted_conts: []const ast.Continuation = if (xm_handlers_name != null)
                                                    xm_terminal_conts.items
                                                else
                                                    flow.body.continuations;
                                                // The other spelling of the same head bind — see
                                                // headLabelBindOnBareReturn.
                                                if (headLabelBindOnBareReturn(&flow, self.all_items)) |label_bind| {
                                                    try self.code_emitter.writeIndent();
                                                    try self.code_emitter.write("const ");
                                                    try emitter.writeBranchName(self.code_emitter, label_bind);
                                                    try self.code_emitter.write(" = ");
                                                    try self.code_emitter.write(defaultHandlerRootBind(flow.inv()));
                                                    try self.code_emitter.write(";\n");
                                                    rooted_conts = try voidifyHeadLabel(self.allocator, rooted_conts);
                                                }
                                                try emitter.emitSubflowContinuationsRooted(self.code_emitter, rooted_conts, 0, indent_str, self.all_items, self.tap_registry, self.type_registry, self.main_module_name, source_event_name, "main_module", event.return_type != null, event, defaultHandlerRootBind(flow.inv()), null, self.all_items);

                                                found_impl = true;
                                            }
                                        }
                                    }
                                }
                            }
                        },
                        else => {},
                    }
                    if (found_impl) break;
                }
            }
        }

        // THEN: Search in module-local items
        if (!found_impl) {
            for (items_to_search) |impl_item| {
                switch (impl_item) {
                    .proc_decl => |proc| {
                        // Skip proc_decl if this is an abstract event with a cross-module override
                        if (has_impl_override) continue;

                        if (proc.path.segments.len == event.path.segments.len) {
                            var matches = true;
                            for (proc.path.segments, 0..) |seg, j| {
                                if (!eql(u8, seg, event.path.segments[j])) {
                                    matches = false;
                                    break;
                                }
                            }
                            if (matches) {
                                // Build selection belongs at calls. Keep the primary
                                // implementation available as an independent reference.
                                if (proc.target) |target| {
                                    if (!eql(u8, target, self.lang)) continue;
                                }

                                // Generate source marker for proc
                                try self.code_emitter.writeIndent();
                                try self.code_emitter.write("// >>> PROC: ");
                                for (proc.path.segments, 0..) |seg, idx| {
                                    if (idx > 0) try self.code_emitter.write(".");
                                    try writeMangledSegment(self.code_emitter, seg);
                                }
                                // Append source location
                                if (proc.location.line > 0) {
                                    try self.code_emitter.write("  [");
                                    try self.code_emitter.write(proc.location.file);
                                    try self.code_emitter.write(":");
                                    var proc_line_buf: [32]u8 = undefined;
                                    const proc_line_str = try std.fmt.bufPrint(&proc_line_buf, "{}", .{proc.location.line});
                                    try self.code_emitter.write(proc_line_str);
                                    try self.code_emitter.write("]");
                                }
                                try self.code_emitter.write("\n");

                                // Both entries share one implementation. All unknown callers
                                // continue through the ordinary synchronized handler.
                                // tree.mint.kz already generates this internal Zig template.
                                // Only that existing mint implementation can take the private
                                // cache slot. Other proc bodies retain the public handler.
                                const mint_prefix = "const __koru_a = koru_cached_allocator();\n";
                                const scoped_mint = use_word_shim and proc.path.segments.len == 1 and
                                    emitter.isTreeMintName(proc.path.segments[0]) and
                                    std.mem.eql(u8, event.return_phantom orelse "", "owned!") and
                                    std.mem.startsWith(u8, proc.body.text, mint_prefix ++ "const __koru_n = __koru_a.create(");
                                if (scoped_mint) {
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("return __koru_mint(__koru_cache.current(), &__koru_event_input);\n");
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("}\n");
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("inline fn __koru_mint(__koru_slot: ?*__koru_cache.Cache, __koru_event_input: *const @This().Input) @This().Output {\n");
                                }
                                const split_append = emitter.PrivateAppends.isAppend(proc.path);
                                if (split_append) {
                                    try self.emitProcMutex(&proc);
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("return handlerPrivate(__koru_event_input);\n");
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("}\n");
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("pub fn handlerPrivate(__koru_event_input: *const @This().Input) @This().Output {\n");
                                }

                                // Collect module-level names to detect shadowing
                                var declared_names = try collectDeclaredNames(items_to_search, self.allocator);
                                defer declared_names.deinit(self.allocator);

                                // Generate implicit input bindings (skip shadowed fields)
                                try self.emitInputBindings(event.input.fields, "const", declared_names.items);

                                // Keep _ = &__koru_event_input for backwards compatibility
                                try self.code_emitter.writeIndent();
                                try self.code_emitter.write("_ = &__koru_event_input;\n");

                                if (!split_append) try self.emitProcMutex(&proc);

                                // `[template]` procs are rendered per-invocation and inlined
                                // at call sites (Stage C `template_processor`); this decl-site
                                // handler is never called, and its body is template text
                                // (`{% %}`, `{{ }}`), not valid host code. Emit an unreachable
                                // stub instead — the same shape the variant path uses below.
                                {
                                    var is_template = false;
                                    for (proc.annotations) |ann| {
                                        if (eql(u8, ann, "template")) {
                                            is_template = true;
                                            break;
                                        }
                                    }
                                    if (is_template) {
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write("unreachable; // [template] proc — inlined at call sites\n");
                                        found_impl = true;
                                        break;
                                    }
                                }

                                if (proc.target) |tag| {
                                    if (!annotation_parser.hasPart(event.annotations, "transform") and !emitter.proc_targets.handlesZig(tag)) {
                                        try emitter.emitUnresolvedVariant(self.code_emitter, self.allocator, tag);
                                        found_impl = true;
                                        break;
                                    }
                                }
                                // Rewrite proc body: replace shadowed field names with __koru_event_input.field
                                var proc_body: []const u8 = proc.body.text;
                                if (scoped_mint) {
                                    try self.code_emitter.write("const __koru_a = __koru_cache.Creator{ .slot = __koru_slot };\n");
                                    proc_body = proc_body[mint_prefix.len..];
                                }
                                for (event.input.fields) |field| {
                                    if (nameIsShadowed(field.name, declared_names.items)) {
                                        const member = try codegen_utils.escapeZigIdentifier(self.allocator, field.name);
                                        const replacement = try std.fmt.allocPrint(self.allocator, "__koru_event_input.{s}", .{member});
                                        proc_body = try replaceIdentifier(self.allocator, proc_body, field.name, replacement);
                                    } else if (codegen_utils.needsEscaping(field.name)) {
                                        // The binding above was emitted escaped (`const @"align" = …`),
                                        // so the body's bare references must be rewritten to the same
                                        // spelling — a Koru param may legally collide with a Zig
                                        // keyword or primitive, and the fix belongs to emission, not
                                        // the author's surface (230_017).
                                        const escaped = try codegen_utils.escapeZigIdentifier(self.allocator, field.name);
                                        proc_body = try replaceIdentifier(self.allocator, proc_body, field.name, escaped);
                                    }
                                }

                                // Rewrite _ = field to _ = &field in proc body.
                                // The emitter generates `_ = &field;` for unused suppression,
                                // so user's `_ = field;` must also use & to avoid Zig's
                                // "pointless discard of local constant" error.
                                for (event.input.fields) |field| {
                                    if (!nameIsShadowed(field.name, declared_names.items)) {
                                        // Escaped params were rewritten to `@"name"` above, so the
                                        // discard in the body now carries that spelling too.
                                        const spelling = try codegen_utils.escapeZigIdentifier(self.allocator, field.name);
                                        const discard_old = try std.fmt.allocPrint(self.allocator, "_ = {s}", .{spelling});
                                        const discard_new = try std.fmt.allocPrint(self.allocator, "_ = &{s}", .{spelling});
                                        proc_body = try replaceIdentifier(self.allocator, proc_body, discard_old, discard_new);
                                    }
                                }

                                // `$mod.` strips to bare here: the body is emitted
                                // inside its own module namespace (lexical scope).
                                proc_body = try emitter.rewriteModToBare(self.allocator, proc_body);

                                // Emit proc body with proper indentation
                                // Calculate indent string based on current indent_level
                                var indent_buf: [64]u8 = undefined;
                                const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                                try self.code_emitter.emitReindentedText(proc_body, indent_str);
                                try self.code_emitter.write("\n");
                                found_impl = true;
                                break;
                            }
                        }
                    },
                    .immediate_impl => |ii| {
                        // Immediate branch return implementation
                        log.debug("    Checking immediate_impl: ", .{});
                        for (ii.event_path.segments) |seg| {
                            log.debug("{s}.", .{seg});
                        }
                        log.debug("\n", .{});

                        if (ii.event_path.segments.len == event.path.segments.len) {
                            var matches = true;
                            for (ii.event_path.segments, 0..) |seg, j| {
                                if (!eql(u8, seg, event.path.segments[j])) {
                                    matches = false;
                                    break;
                                }
                            }
                            if (matches) {
                                const bc = &ii.value;
                                log.debug("    Found matching immediate_impl!\n", .{});
                                try self.emitImmediateImplBody(event, bc);
                                found_impl = true;
                                break;
                            }
                        }
                    },
                    .flow => |flow| {
                        // Flow-based implementation (only match flows with impl_of set)
                        if (flow.impl_of) |impl_path| {
                            // Variant arms are emitted as separate handler__<mangled>
                            // functions further down. The main handler only uses the
                            // unvariant arm (the default).
                            if (flow.impl_variant != null) continue;

                            log.debug("    Checking impl flow: ", .{});
                            for (impl_path.segments) |seg| {
                                log.debug("{s}.", .{seg});
                            }
                            log.debug("\n", .{});

                            if (impl_path.segments.len == event.path.segments.len) {
                                var matches = true;
                                for (impl_path.segments, 0..) |seg, j| {
                                    if (!eql(u8, seg, event.path.segments[j])) {
                                        matches = false;
                                        break;
                                    }
                                }
                                if (matches) {
                                    log.debug("    Found matching impl flow!\n", .{});
                                    const prior_appends = self.code_emitter.private_appends;
                                    defer self.code_emitter.private_appends = prior_appends;
                                    self.code_emitter.private_appends = emitter.PrivateAppends.analyze(&flow.body);
                                    try self.emitSubflowMarker(&flow);
                                    // Tail self-continuation detection: if this flow
                                    // re-enters its own event in tail position and forwards
                                    // the result unchanged, lower the handler as a `while
                                    // (true)` loop over `var` input bindings (see
                                    // emitter_helpers.flowContainsSelfTailForward / the
                                    // per-site `emitSelfTailReentry`). Computed here so the
                                    // binding kind, the loop wrapper, and the per-ctx flag
                                    // below all share one decision. `pre_label` flows keep
                                    // their own state-loop lowering, so we don't double-wrap.
                                    var dummy_ctx = emitter.EmissionContext{
                                        .allocator = self.allocator,
                                        .main_module_name = self.main_module_name,
                                        .ast_items = self.all_items,
                                    };
                                    const self_loop_canonical = emitter.buildCanonicalEventName(&event.path, self.allocator, self.main_module_name) catch null;
                                    defer if (self_loop_canonical) |c| self.allocator.free(c);
                                    const is_self_loop = if (self_loop_canonical) |c|
                                        (flow.pre_label == null and emitter.flowContainsSelfTailForward(flow.body.continuations, c, &dummy_ctx))
                                    else
                                        false;

                                    // Flat-continuation emission: decided in the
                                    // pre-handler scan above — this flow is the
                                    // impl (we're inside `if (matches)`), so a
                                    // non-null flat_flow means this body lowers
                                    // to a sentinel push + eval-segment call and
                                    // the segments are already emitted. See
                                    // emitter_helpers.emitFlatSegments /
                                    // emitFlatHandlerBody.
                                    // An explicit unrolled machine (pass-set
                                    // inline_body) takes precedence over the
                                    // derived segment lowering — the peel pass
                                    // owns this flow's body; the emitted
                                    // __koru_seg_* decls go dead (lazily
                                    // unanalyzed) and is_flat must read false
                                    // so input bindings still emit.
                                    // Only the peel pass's machine carries the
                                    // __koru_unroll_ label — other transforms'
                                    // inline_body (templates, pre-transforms)
                                    // must not lose flat/self-loop lowering.
                                    const unroll_body = if (flow.inline_body) |ib|
                                        std.mem.indexOf(u8, ib, "__koru_unroll_") != null
                                    else
                                        false;
                                    // Same carve-out for collapse-recursion's
                                    // machine — it carries the __koru_collapse_
                                    // label and likewise owns its flow's body.
                                    const collapse_body = if (flow.inline_body) |ib|
                                        std.mem.indexOf(u8, ib, "__koru_collapse_") != null
                                    else
                                        false;
                                    const is_flat = flat_flow != null and !unroll_body and !collapse_body;

                                    // Generate implicit input bindings for consistency with procs
                                    // (skipped for flat: the segment call reads
                                    // __koru_event_input fields directly).
                                    if (!is_flat) {
                                        // Self-loop handlers reassign these
                                        // (tail-call args), so they must be `var`.
                                        try self.emitInputBindings(event.input.fields, if (is_self_loop) "var" else "const", null);
                                    }
                                    try self.code_emitter.writeIndent();
                                    try self.code_emitter.write("_ = &__koru_event_input;\n");

                                    // Wrap the body in a labeled `while (true)` so the tail
                                    // self-call lowers to `continue :label` (see
                                    // `emitSelfTailReentry`). The loop only exits via the
                                    // terminal branch's `return`; the `unreachable` after
                                    // mirrors how `#label` loops terminate. Flat-emitted
                                    // bodies emit their own labeled loop inside
                                    // emitFlatHandlerBody — same label, so the shared
                                    // reentry lowering applies — and must not be
                                    // double-wrapped here. Pass-set inline_body (the
                                    // pass-set machine) is likewise self-contained:
                                    // no reentry `continue` exists to target the label.
                                    const wrap_loop = is_self_loop and !is_flat and !unroll_body and !collapse_body;
                                    const pair_steps = wrap_loop and self.pairFloatRecurrence(event, &flow);
                                    if (wrap_loop) {
                                        try self.code_emitter.writeIndent();
                                        // A runtime continue ends the one-trip loop, advancing
                                        // to the next inline copy without crossing a comptime
                                        // continue boundary. A return still exits immediately.
                                        if (pair_steps) {
                                            try self.code_emitter.write("while (true) { inline for (0..(if (@import(\"builtin\").mode == .ReleaseFast) 2 else 1)) |_| { __koru_self_loop: for (0..1) |_| {\n");
                                        } else {
                                            try self.code_emitter.write("__koru_self_loop: while (true) {\n");
                                        }
                                        self.code_emitter.indent_level += 1;
                                    }

                                    // for/if/capture/~const set preamble_code to REPLACE the call (then inline
                                    // their continuations, no handler). A routed transform (field:new.on-stack→
                                    // new-instack) marks its invocation @preamble_then_call: emit the preamble
                                    // (stack vars) here, then fall through to the NORMAL handler call below.
                                    const keep_call = blk_kc: {
                                        for (flow.inv().marks) |mark| {
                                            if (std.mem.eql(u8, mark, "@preamble_then_call")) break :blk_kc true;
                                        }
                                        break :blk_kc false;
                                    };
                                    if (flow.preamble_code != null and keep_call) {
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write(flow.preamble_code.?);
                                        try self.code_emitter.write("\n");
                                    }

                                    // Subflow-implemented effects: the impl head FIRES one of the
                                    // event's own effect arms by CALLING it (`ping = pong(x)`,
                                    // `query = ask(q): a => done a`, multi-arm consumed as `|`
                                    // branches). Route through emitFlow with the implemented
                                    // event in context — the arm-call lowers to `__H.<arm>(...)`
                                    // and the resume sum drives the continuation switch.
                                    if (emitter.findEffectArm(event, &flow.inv().path) != null) {
                                        var arm_fire_ctx = emitter.EmissionContext{
                                            .allocator = self.allocator,
                                            .ast_items = self.all_items,
                                            .tap_registry = self.tap_registry,
                                            .type_registry = self.type_registry,
                                            .main_module_name = self.main_module_name,
                                            .is_sync = true,
                                            .in_handler = true,
                                            .impl_event_decl = event,
                                            .bare_return_active = event.return_type != null,
                                        };
                                        try emitter.emitFlow(self.code_emitter, &arm_fire_ctx, &flow);
                                    } else if (is_flat) {
                                        // Flat-continuation lowering: the
                                        // segments were already emitted before
                                        // the handler; the body is a sentinel
                                        // push + eval-segment call. See
                                        // emitter_helpers.emitFlatHandlerBody.
                                        // A bounded memo probe may return early. A miss
                                        // falls through to the original segment machine.
                                        if (flow.inv().preamble_code) |probe| {
                                            if (std.mem.startsWith(u8, probe, "//@koru:inline_stmt\nconst __koru_memo ="))
                                                try self.code_emitter.write(probe);
                                        }
                                        try emitter.emitFlatHandlerBody(self.code_emitter, event);
                                    } else
                                    // Check if the flow has preamble_code (from transforms like ~for, ~if, ~capture)
                                    // This means the flow contains a ForeachNode/ConditionalNode/CaptureNode in continuations
                                    if (flow.preamble_code != null and !keep_call) {
                                        const preamble = flow.preamble_code.?;
                                        // Emit the preamble (usually a comment like "// ~for transformed")
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write(preamble);
                                        try self.code_emitter.write("\n");

                                        // Create an emission context for continuation emission
                                        // NOTE: is_sync = true prevents "try" from being emitted (handlers don't return errors)
                                        var emitter_ctx = self.handlerEmissionContext(event, is_self_loop, self_loop_canonical);

                                        // Emit continuation bodies directly - the continuations contain the control flow node
                                        var result_counter: usize = 0;
                                        for (flow.body.continuations) |*cont| {
                                            try emitter.emitContinuationBody(self.code_emitter, &emitter_ctx, cont, &result_counter);
                                        }
                                    } else if (flow.inline_body orelse flow.inv().inline_body) |inline_code| {
                                        // `orelse flow.inv().inline_body`: a nested template
                                        // invocation (`~for` under a `! query` arm) is rendered onto
                                        // `node.invocation.inline_body` by renderNestedTemplates;
                                        // when a transform (std/store:query) then moves that node
                                        // into a synthesized sweepbody flow's HEAD, the body rides
                                        // on the invocation — `flow.inline_body` stays null. The
                                        // raw-handler path below would emit `for_event.handler(
                                        // .{ .expr = 0..9 })` — a dropped loop plus a verbatim
                                        // range literal, which is invalid Zig. JS reaches this
                                        // through emitInvocationWithContinuations' `inv.inline_body`
                                        // check (js_emitter.zig); the subflow dispatch needs the
                                        // same reading. `head_was_replaced` below already knew the
                                        // shape could exist — it just arrived too late to help.
                                        // Check if continuations have named branches (need switch)
                                        const has_named_branches = blk: {
                                            for (flow.body.continuations) |cont| {
                                                if (cont.branch.len > 0) break :blk true;
                                            }
                                            break :blk false;
                                        };

                                        if (has_named_branches) {
                                            // A statement-style template head (e.g. `std/control:if` in
                                            // VALUE-return position) hands off to its named continuations
                                            // via `__koru_continue_N` markers, NOT a value-producing union.
                                            // Route it through the shared inline-body node emitter (the same
                                            // path `emitFlow` uses for top-level inline templates), which
                                            // resolves those markers into the continuation bodies. The
                                            // `const result = <body>; switch(result)` path below would leave
                                            // the markers raw and emit the `if` as statement-blocks. 320_096.
                                            const inline_stmt_marker = "//@koru:inline_stmt\n";
                                            if (std.mem.indexOf(u8, inline_code, inline_stmt_marker) != null) {
                                                var inline_ctx = self.handlerEmissionContext(event, is_self_loop, self_loop_canonical);
                                                var inline_result_counter: usize = 0;
                                                try emitter.emitInlineBodyNode(self.code_emitter, &inline_ctx, inline_code, flow.body.continuations, &flow.inv().path, &inline_result_counter, flow.inv().return_binding);
                                            } else {
                                                // Branching continuations -- emit: const result = <inline>; switch(result) { ... }
                                                try self.code_emitter.writeIndent();
                                                try self.code_emitter.write("const __koru_result = ");
                                                var label_ctx = emitter.EmissionContext{ .allocator = self.allocator };
                                                try emitter.writeInlineCodeWithLabel(self.code_emitter, &label_ctx, inline_code);
                                                try self.code_emitter.write(";\n");

                                                var indent_buf: [64]u8 = undefined;
                                                const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                                                const source_event_name = try emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, self.main_module_name);
                                                try emitter.emitSubflowContinuations(self.code_emitter, flow.body.continuations, 0, indent_str, items_to_search, self.tap_registry, self.type_registry, self.main_module_name, source_event_name, "main_module", event.return_type != null, event, if (is_self_loop and !is_flat) self_loop_canonical else null, flow.inv().return_binding, self.all_items);
                                            }
                                        } else {
                                            // Void/pipeline continuations after an inline-transform head.
                                            // ONE route: emitInlineBodyNode — the same helper `emitFlow`
                                            // uses for a top-level inline template, and the same one the
                                            // inline_stmt_marker path above takes. It emits the rendered
                                            // head AND walks the void continuations, so every later step
                                            // of the chain is emitted; a bound value (`sub = fmt:ln(...):
                                            // l |> use l`) materialises as `const l = <labeled block>`
                                            // (020_061), and a void `branch_constructor` arm still lowers
                                            // to `return .{ ... }` through emitPipelineStep's "_" result.
                                            //
                                            // Nothing here may hand-roll a second walk over
                                            // flow.body.continuations. A local walk that lowers only the
                                            // node kinds it happens to know drops the rest in silence —
                                            // `sub = std/io:print.ln("a") |> anything()` compiles to the
                                            // head alone, runs, and exits 0. emitFlow routes every
                                            // top-level inline body through this one helper for exactly
                                            // that reason; a subflow body is the same chain and takes the
                                            // same route. 210_176.
                                            var bound_ctx = self.handlerEmissionContext(event, is_self_loop, self_loop_canonical);
                                            var bound_result_counter: usize = 0;
                                            try emitter.emitInlineBodyNode(self.code_emitter, &bound_ctx, inline_code, flow.body.continuations, &flow.inv().path, &bound_result_counter, flow.inv().return_binding);
                                        }
                                    } else if (flow.pre_label != null) {
                                        // Label fold on the subflow RHS (`~spin = #loop step(...)`):
                                        // route through emitFlow, which owns the pre_label state-loop
                                        // lowering (state vars + `label: while` + looping/terminal
                                        // branch split). in_handler makes terminal branch
                                        // constructors emit `return .{ ... }`.
                                        var label_fold_ctx = emitter.EmissionContext{
                                            .allocator = self.allocator,
                                            .ast_items = self.all_items,
                                            .tap_registry = self.tap_registry,
                                            .type_registry = self.type_registry,
                                            .main_module_name = self.main_module_name,
                                            .is_sync = true,
                                            .in_handler = true,
                                            .self_loop_active = is_self_loop,
                                            .self_loop_event_canonical = self_loop_canonical,
                                            .impl_event_decl = event,
                                            // Bare-return `-> T`: the loop-EXIT arm produces the
                                            // event's value (`| done e -> e`), so it must `return e;`
                                            // not discard. Same signal as the switch path (020_025);
                                            // this is the label-fold sibling (020_028).
                                            .bare_return_active = event.return_type != null,
                                        };
                                        try emitter.emitFlow(self.code_emitter, &label_fold_ctx, &flow);
                                    } else {
                                        // Check if the invoked event has mutable branches.
                                        // items_to_search is the ENCLOSING MODULE's own items, so a
                                        // call into a SIBLING module (`orisha:serve` implemented as a
                                        // flow over `orisha/pump:run`) resolved to null here — and a
                                        // null invoked_event silently disabled both the effect-arm
                                        // partition below and the mutable check. Fall back to the
                                        // program-wide, module-qualifier-aware lookup the top-level
                                        // invocation path already uses.
                                        const invoked_event = self.findEventDeclInItems(items_to_search, &flow.inv().path) orelse
                                            emitter.findEventDeclByPath(self.all_items, &flow.inv().path);

                                        // Effect-branches phase 3b, at a SUBFLOW head. An event
                                        // with `!` branches lowers to
                                        // `handler(input, comptime __H: type)`, so its arms ride
                                        // in as a synthesized Handlers struct passed second.
                                        // emitFlow does this dance at a top-level site and
                                        // emitContinuationBody does it mid-chain; a subflow body
                                        // reached neither, so `~drive = beats(k) ! beat …` emitted
                                        // the no-effect call form and dropped the arm on the floor
                                        // (400_175). Partition here, emit the struct BEFORE the
                                        // call line, and switch over terminal arms only.
                                        var sf_effect_conts: std.ArrayList(ast.Continuation) = .empty;
                                        defer sf_effect_conts.deinit(self.allocator);
                                        var sf_terminal_conts: std.ArrayList(ast.Continuation) = .empty;
                                        defer sf_terminal_conts.deinit(self.allocator);
                                        var sf_handlers_name: ?[]const u8 = null;
                                        defer if (sf_handlers_name) |h| self.allocator.free(h);

                                        if (invoked_event) |inv_ed| {
                                            var inv_has_effect = false;
                                            for (inv_ed.branches) |b| {
                                                if (b.kind == .effect) {
                                                    inv_has_effect = true;
                                                    break;
                                                }
                                            }
                                            if (inv_has_effect) {
                                                for (flow.body.continuations) |c| {
                                                    if (c.kind == .effect) {
                                                        try sf_effect_conts.append(self.allocator, c);
                                                    } else {
                                                        try sf_terminal_conts.append(self.allocator, c);
                                                    }
                                                }
                                                // The handler signature carries `comptime __H`
                                                // whenever the DECL has `!` branches — even when
                                                // the consumer arms none of them (all optional).
                                                // Synthesize the (empty) struct anyway or the call
                                                // below goes out with 1 arg against a 2-arg handler.
                                                const hname = try std.fmt.allocPrint(self.allocator, "Handlers_{d}", .{self.handlers_sf_counter});
                                                self.handlers_sf_counter += 1;
                                                sf_handlers_name = hname;
                                                var h_ctx = emitter.EmissionContext{
                                                    .allocator = self.allocator,
                                                    .ast_items = self.all_items,
                                                    .program_items = self.all_items,
                                                    .tap_registry = self.tap_registry,
                                                    .type_registry = self.type_registry,
                                                    .main_module_name = self.main_module_name,
                                                    .is_sync = true,
                                                    .in_handler = true,
                                                    .impl_event_decl = event,
                                                };
                                                try emitter.emitHandlersStruct(self.code_emitter, &h_ctx, hname, sf_effect_conts.items, inv_ed);
                                            }
                                        }

                                        // Generate the invocation of the inner event
                                        try self.code_emitter.writeIndent();
                                        const needs_mutable = if (invoked_event) |invoked| blk: {
                                            for (invoked.branches) |branch| {
                                                for (branch.annotations) |ann| {
                                                    if (std.mem.eql(u8, ann, "mutable")) {
                                                        break :blk true;
                                                    }
                                                }
                                            }
                                            break :blk false;
                                        } else false;

                                        // IMPL MARKER HEAD: an impl flow's root
                                        // invocation names its own event with
                                        // args=[] — it is the `~t =` entry marker,
                                        // not a call. Emitting `t_event.handler(...)`
                                        // here recurses into the impl itself
                                        // (stack overflow at runtime; toolchain-gaps
                                        // 16). The body continuations carry the real
                                        // chain; `result` is only a discard target.
                                        const impl_marker_head = flow.impl_of != null and
                                            flow.inv().args.len == 0 and
                                            event.return_type == null and
                                            flow.inv().path.segments.len == event.path.segments.len and
                                            blk: {
                                                for (flow.inv().path.segments, event.path.segments) |a, b| {
                                                    if (!std.mem.eql(u8, a, b)) break :blk false;
                                                }
                                                break :blk true;
                                            };
                                        if (impl_marker_head) {
                                            try self.code_emitter.write("const __koru_result: @This().Output = undefined;\n");
                                        } else {
                                        if (needs_mutable) {
                                            try self.code_emitter.write("var __koru_result = ");
                                        } else {
                                            // NB: this path handles a root `: bind` by
                                            // ALIASING below (`const <bind> = result;`),
                                            // unlike the default-handler paths which name
                                            // the const directly — keep `result` here.
                                            try self.code_emitter.write("const __koru_result = ");
                                        }

                                        // Check if this is a self-call (impl calling the same event to delegate to default)
                                        // This happens in override patterns like: ~mod:foo = foo(x: 42) | ok |> ...
                                        const is_self_call = blk: {
                                            if (!has_impl_override) break :blk false;
                                            if (flow.inv().path.segments.len != event.path.segments.len) break :blk false;
                                            for (flow.inv().path.segments, 0..) |seg, j| {
                                                if (!std.mem.eql(u8, seg, event.path.segments[j])) break :blk false;
                                            }
                                            break :blk true;
                                        };

                                        if (is_self_call) {
                                            // Self-call: delegate to _default_handler
                                            try self.code_emitter.write("_default_handler(&.{");
                                        } else {
                                            // Regular call: use the event handler
                                            // Check if event is module-qualified
                                            try writeMangledHandlerPrefix(self.code_emitter, &flow.inv().path, self.main_module_name);
                                            // VARIANT SELECTION AT A SUBFLOW HEAD. Only the
                                            // top-level invocation path consulted the registry, so a
                                            // `~[build(x)]std/build:variants` selection was dropped on
                                            // the floor for any call written inside a flow that
                                            // implements another event. Build the canonical key the
                                            // SAME way emitInvocationWithBinding does — module
                                            // qualifier, ':', segments joined by '.', and NO
                                            // main-module fallback, because that is the spelling
                                            // build:variants registers under. A second spelling of
                                            // this key is the bug, not a fix for it.
                                            try self.code_emitter.write("_event.");
                                            const sf_variant: ?[]const u8 = if (flow.inv().variant) |v| blk: {
                                                // A [norun] event's call site is declaration
                                                // data — `|variant` is collector metadata
                                                // (stack's `service(db)|dev`), not proc
                                                // dispatch. Keep it only when a variant
                                                // proc was actually declared; the event
                                                // struct has no `handler__<v>` otherwise.
                                                if (self.findEventDeclInItems(self.all_items, &flow.inv().path)) |sf_ed| {
                                                    var sf_norun = false;
                                                    for (sf_ed.annotations) |ann| {
                                                        if (std.mem.eql(u8, ann, "norun")) {
                                                            sf_norun = true;
                                                            break;
                                                        }
                                                    }
                                                    if (sf_norun) {
                                                        const sf_vprocs = emitter.findVariantProcsByPath(self.allocator, self.all_items, &flow.inv().path) catch &.{};
                                                        defer self.allocator.free(sf_vprocs);
                                                        var sf_found = false;
                                                        for (sf_vprocs) |vp| {
                                                            if (vp.target) |t| {
                                                                if (std.mem.eql(u8, t, v)) {
                                                                    sf_found = true;
                                                                    break;
                                                                }
                                                            }
                                                        }
                                                        if (!sf_found) break :blk null;
                                                    }
                                                }
                                                break :blk v;
                                            } else blk: {
                                                const key = emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, null) catch break :blk null;
                                                defer self.allocator.free(key);
                                                break :blk emitter.getVariant(key);
                                            };
                                            if (sf_variant) |tag| {
                                                const path = if (self.findEventDeclInItems(self.all_items, &flow.inv().path)) |ed| &ed.path else &flow.inv().path;
                                                try emitter.proc_targets.request(path, tag);
                                            }
                                            try emitter.writeHandlerName(self.code_emitter, self.allocator, sf_variant);
                                            try self.code_emitter.write("(&.{");
                                        }

                                        // Write arguments, mapping from input parameters
                                        // Look up event signature to get parameter names for positional args
                                        const event_canonical_name = try emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, self.main_module_name);
                                        defer self.allocator.free(event_canonical_name);
                                        const event_type = self.type_registry.getEventType(event_canonical_name);
                                        var value_ctx = emitter.EmissionContext{
                                            .allocator = self.allocator,
                                            .main_module_name = self.main_module_name,
                                        };

                                        for (flow.inv().args, 0..) |arg, k| {
                                            if (k > 0) try self.code_emitter.write(", ");
                                            try self.code_emitter.write(" .");

                                            // Resolve the parameter this arg binds: a bare
                                            // pun names its field even when appended late;
                                            // index is the fallback for a name that is no
                                            // field (ast.resolveArgParamName).
                                            const param_name = if (event_type) |et| blk: {
                                                if (et.input_shape) |shape| {
                                                    break :blk ast.resolveArgParamName(arg, k, shape.fields);
                                                }
                                                break :blk arg.name;
                                            } else arg.name;

                                            try emitter.writeBranchName(self.code_emitter, param_name);
                                            try self.code_emitter.write(" = ");

                                            // A Source param must emit the
                                            // `__koru_ast.Source{...}` literal —
                                            // never the captured text raw, which
                                            // splices Koru syntax into Zig. Same
                                            // twin checks as emitArgs: the decl
                                            // field, then arg.source_value for
                                            // callees the decl lookup misses.
                                            // A source-block arg bound to a
                                            // NON-Source field transports its
                                            // captured text as a quoted string —
                                            // `tor { ... }` feeding `source:
                                            // string` — never the Source struct.
                                            var sf_is_source = arg.source_value != null;
                                            var sf_fixed_array = false;
                                            var sf_text_only = false;
                                            if (invoked_event) |inv_event| {
                                                var sf_field_seen = false;
                                                for (inv_event.input.fields) |*field| {
                                                    if (std.mem.eql(u8, field.name, param_name)) {
                                                        sf_field_seen = true;
                                                        sf_is_source = field.is_source;
                                                        if (field.type.len > 1 and field.type[0] == 91 and field.type[1] >= 48 and field.type[1] <= 57) sf_fixed_array = true;
                                                        break;
                                                    }
                                                }
                                                sf_text_only = arg.source_value != null and sf_field_seen and !sf_is_source;
                                            }

                                            if (sf_text_only) {
                                                try self.code_emitter.writeZigStringLiteral(arg.value);
                                            } else if (sf_is_source) {
                                                try emitter.emitSourceValue(self.code_emitter, &arg);
                                            } else if (emitter.isKoruArrayLiteralValue(arg.value)) {
                                                const field = blk: {
                                                    if (invoked_event) |inv_event| {
                                                        for (inv_event.input.fields) |*field| {
                                                            if (std.mem.eql(u8, field.name, param_name)) {
                                                                break :blk field;
                                                            }
                                                        }
                                                    }
                                                    break :blk null;
                                                };
                                                if (field) |field_info| {
                                                    try emitter.emitArrayLiteralForField(self.code_emitter, &value_ctx, field_info, arg.value);
                                                } else {
                                                    return error.ArrayLiteralMissingType;
                                                }
                                            } else {
                                                const __lv2 = std.mem.trim(u8, arg.value, " \t");
                                                var simple_lv2 = __lv2.len > 0 and (__lv2[0] == '_' or std.ascii.isAlphabetic(__lv2[0]));
                                                if (simple_lv2) {
                                                    for (__lv2) |ch| {
                                                        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.') {
                                                            simple_lv2 = false;
                                                            break;
                                                        }
                                                    }
                                                }
                                                if (simple_lv2) {
                                                    try self.code_emitter.write("if (@typeInfo(@TypeOf(");
                                                    try emitter.emitValue(self.code_emitter, &value_ctx, arg.value);
                                                    try self.code_emitter.write(")) == .array) &(");
                                                    try emitter.emitValue(self.code_emitter, &value_ctx, arg.value);
                                                    try self.code_emitter.write(") else ");
                                                    try emitter.emitValue(self.code_emitter, &value_ctx, arg.value);
                                                } else {
                                                    try emitter.emitValue(self.code_emitter, &value_ctx, arg.value);
                                                }
                                            }
                                        }
                                        // OPTIONAL PARAMETER INJECTION — the twin of
                                        // emitArgs's block on the top-level path (400_180):
                                        // an omitted `?T` parameter fills with null here
                                        // too, or the input struct literal is missing a
                                        // field entirely.
                                        if (event_type) |et| {
                                            if (et.input_shape) |shape| {
                                                var emitted_so_far = flow.inv().args.len;
                                                for (shape.fields) |field| {
                                                    if (!(field.type.len > 0 and field.type[0] == '?')) continue;
                                                    var already_provided = false;
                                                    for (flow.inv().args) |arg| {
                                                        if (std.mem.eql(u8, arg.name, field.name)) {
                                                            already_provided = true;
                                                            break;
                                                        }
                                                    }
                                                    if (already_provided) continue;
                                                    if (emitted_so_far > 0) try self.code_emitter.write(",");
                                                    try self.code_emitter.write(" .");
                                                    try emitter.writeBranchName(self.code_emitter, field.name);
                                                    try self.code_emitter.write(" = null");
                                                    emitted_so_far += 1;
                                                }
                                            }
                                        }
                                        // NOTE: Comptime injection of program/allocator is now handled
                                        // by emitArgs in emitter_helpers.zig
                                        if (sf_handlers_name) |hname| {
                                            try self.code_emitter.write(" }, ");
                                            try self.code_emitter.write(hname);
                                            try self.code_emitter.write(");\n");
                                        } else {
                                            try self.code_emitter.write(" });\n");
                                        }
                                        }

                                        // A head with no continuations has no switch to
                                        // consume `result` — discard-guard it (same hygiene
                                        // as nested_result_N in arm emission).
                                        //
                                        // Unless a transform replaced the head with its own
                                        // inline body: then no `const result` was written and
                                        // the guard names something that does not exist. It
                                        // is unreachable code after the dispatch's returns,
                                        // so Zig's only complaint is the undeclared name —
                                        // which lands AFTER a correct router and reads as if
                                        // the router were at fault.
                                        const head_was_replaced = flow.inline_body != null or flow.inv().inline_body != null;
                                        // Effect arms have already moved to Handlers. Only terminal
                                        // arms remain to consume the result (as in the cross-module path).
                                        const no_terminals = if (sf_handlers_name != null)
                                            sf_terminal_conts.items.len == 0
                                        else
                                            flow.body.continuations.len == 0;
                                        if (no_terminals and flow.inv().return_binding == null and !head_was_replaced) {
                                            try self.code_emitter.writeIndent();
                                            try self.code_emitter.write("_ = &__koru_result;\n");
                                        }

                                        // Bare-return bind at a subflow head
                                        // (`~run-one = create(): r |> work(r)`): alias `result`
                                        // to the call-site binding so downstream steps reference
                                        // it. The head stays `result` for the continuation
                                        // machinery; the alias also marks `result` used.
                                        // A `: _` head capture is a discard, not an alias —
                                        // `const _ = result` is not legal Zig, and `_ = result`
                                        // fights the mark-used below, so it emits nothing.
                                        if (flow.inv().return_binding) |rb| {
                                            if (!std.mem.eql(u8, rb, "_")) {
                                                try self.code_emitter.writeIndent();
                                                try self.code_emitter.write("const ");
                                                try emitter.writeBranchName(self.code_emitter, rb);
                                                try self.code_emitter.write(" = __koru_result;\n");
                                            }
                                        }

                                        // The other spelling of the same head bind — see
                                        // headLabelBindOnBareReturn.
                                        var sf_head_label_conts: ?[]ast.Continuation = null;
                                        if (headLabelBindOnBareReturn(&flow, items_to_search)) |label_bind| {
                                            if (!std.mem.eql(u8, label_bind, "_")) {
                                                try self.code_emitter.writeIndent();
                                                try self.code_emitter.write("const ");
                                                try emitter.writeBranchName(self.code_emitter, label_bind);
                                                try self.code_emitter.write(" = __koru_result;\n");
                                            }
                                            sf_head_label_conts = try voidifyHeadLabel(self.allocator, flow.body.continuations);
                                        }

                                        // Generate switch on result
                                        // Calculate indent string for emitSubflowContinuations
                                        var indent_buf: [64]u8 = undefined;
                                        const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);

                                        // Build canonical source event name for tap emission
                                        const source_event_name = try emitter.buildCanonicalEventName(&flow.inv().path, self.allocator, self.main_module_name);

                                        // Terminal arms only when a Handlers struct took the
                                        // effect arms: those are already emitted as its static
                                        // fns, and a switch prong for `! beat` would name a
                                        // branch Output does not carry.
                                        const sf_switch_conts: []const ast.Continuation = if (sf_handlers_name != null)
                                            sf_terminal_conts.items
                                        else if (sf_head_label_conts) |patched|
                                            patched
                                        else
                                            flow.body.continuations;
                                        try emitter.emitSubflowContinuations(self.code_emitter, sf_switch_conts, 0, indent_str, items_to_search, self.tap_registry, self.type_registry, self.main_module_name, source_event_name, "main_module", event.return_type != null, event, if (is_self_loop and !is_flat) self_loop_canonical else null, flow.inv().return_binding, self.all_items);
                                    }
                                    // Close the self-loop `while (true)` wrapper opened before the
                                    // body dispatch. The body always exits via `return` (terminal
                                    // branch) or `continue` (tail self-call), so the loop never
                                    // falls through; `unreachable` tells Zig that, matching the
                                    // `#label` loop termination shape. Pass-set inline_body
                                    // (unrolled or collapsed machine) never opened the
                                    // wrapper — skip the close or it emits a stray brace +
                                    // unreachable at struct level.
                                    if (wrap_loop) {
                                        // A void Output has no produce to
                                        // `return` — a path that completes
                                        // the flow body must exit the
                                        // handler here or the `while (true)`
                                        // re-runs it forever (gap 31). But a
                                        // body whose every path re-enters
                                        // has no completer — the `return;`
                                        // is unreachable and Zig refuses
                                        // it, so emit it only when a
                                        // completing path exists (gap 33).
                                        if (self_loop_canonical) |canonical| {
                                            if (emitter.eventOutputIsVoid(event) and
                                                !emitter.selfLoopAllPathsContinue(&flow, canonical, &dummy_ctx))
                                            {
                                                try self.code_emitter.writeIndent();
                                                try self.code_emitter.write("return;\n");
                                            }
                                        }
                                        self.code_emitter.indent_level -= 1;
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write(if (pair_steps) "} } }\n" else "}\n");
                                        try self.code_emitter.writeIndent();
                                        try self.code_emitter.write("unreachable;\n");
                                    }
                                    found_impl = true;
                                    break;
                                }
                            }
                        }
                    },
                    else => {},
                }
            }
        }

        // NOTE: Special case for compiler.coordinate removed - abstract/impl handles it

        // THE LOUD HOLE. Nothing implements this event, and an empty body here
        // would have to invent the answer — a value out of nothing, or a choice
        // between outcomes made by taking the first arm. The program is allowed
        // to be built in this state (a scaffold: the whole application written
        // as flow with its boxes still empty, run before anything fills them),
        // but reaching an empty box must be unmissable. Announce and die.
        //
        // The refusal (KORU047) still rejects this at compile time wherever it
        // can see the whole picture; this is what happens where it cannot —
        // most of all in a program carrying test blocks, which stands that
        // refusal down for everything (395_012).
        // `[abstract]` is NOT exempt. The contract that an implementation exists
        // somewhere is checked at the invocation, upstream of the passes that
        // rewrite implementations — and one of those passes can take the
        // implementation away again, which is what resolve_abstract_impl did to
        // every lone implementation until 430_057 pinned it. A guard that runs
        // before the hole can reopen does not guard the hole. This one reads the
        // program actually being emitted, so nothing downstream can outrun it.
        //
        // The exemption used to be justified by 030_016 "calling a dispatch stub
        // during comptime evaluation". It was not: that test's own implementation
        // was the one being renamed away, so it reached this guard because it
        // genuinely had no implementation left. With the pairing fixed it sets
        // found_impl and never arrives here. An abstract with a real
        // implementation behind it cannot reach this line.
        if (!found_impl and ast.stubWouldFabricate(event)) {
            const hole_name = try std.mem.join(self.allocator, ".", event.path.segments);
            defer self.allocator.free(hole_name);
            const msg = try std.fmt.allocPrint(
                self.allocator,
                "koru: reached `{s}`, which nothing implements — this program was built with the box still empty",
                .{hole_name},
            );
            defer self.allocator.free(msg);
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &__koru_event_input;\n");
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("@panic(");
            try self.code_emitter.writeZigStringLiteral(msg);
            try self.code_emitter.write(");\n");
            // A body WAS written; suppress the fabricating placeholder below.
            found_impl = true;
        }

        if (!found_impl) {
            // Add unused parameter suppression
            // Use & to suppress regardless of whether parameter is accessed
            try self.code_emitter.writeIndent();
            try self.code_emitter.write("_ = &__koru_event_input;\n");

            // Effect branches (`!`) lower into the synthesized Handlers struct,
            // NOT Output — so the synthesized default return must use the first
            // TERMINAL branch. For an effect-only event, Output is void (handled
            // by the else). For a template-proc event (e.g. `~for`) this bare
            // handler is never actually called — invocations inline at the call
            // site — but it must still type-check against Output.
            const synth_terminal: ?ast.Branch = blk: {
                for (event.branches) |b| {
                    if (b.kind != .effect) break :blk b;
                }
                break :blk null;
            };
            if (synth_terminal) |first_branch| {

                // Check for identity type (single __type_ref field)
                const is_identity = first_branch.payload.fields.len == 1 and
                    eql(u8, first_branch.payload.fields[0].name, "__type_ref");

                // AUTO-PROC SYNTHESIS: Check if we can generate a passthrough
                // Conditions: single branch, all output fields have matching input fields
                const can_passthrough = blk: {
                    if (event.branches.len != 1) break :blk false;
                    for (first_branch.payload.fields) |out_field| {
                        var found_match = false;
                        for (event.input.fields) |in_field| {
                            if (eql(u8, out_field.name, in_field.name)) {
                                // Compare base types (strip phantom annotations like <state!>)
                                const out_base = stripPhantom(out_field.type);
                                const in_base = stripPhantom(in_field.type);
                                if (eql(u8, out_base, in_base)) {
                                    found_match = true;
                                    break;
                                }
                            }
                        }
                        if (!found_match) break :blk false;
                    }
                    break :blk first_branch.payload.fields.len > 0;
                };

                // Return with proper field values
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("return .{ .");
                try emitter.writeBranchName(self.code_emitter, first_branch.name);
                try self.code_emitter.write(" = ");

                if (is_identity) {
                    // Identity type: emit value directly (no struct wrapper)
                    const field_type = first_branch.payload.fields[0].type;
                    if (can_passthrough) {
                        // Passthrough: use input value
                        try self.code_emitter.write("__koru_event_input.");
                        try self.code_emitter.write(first_branch.payload.fields[0].name);
                    } else if (eql(u8, field_type, "i32") or eql(u8, field_type, "i64") or
                        eql(u8, field_type, "u32") or eql(u8, field_type, "u64") or
                        eql(u8, field_type, "usize") or eql(u8, field_type, "isize"))
                    {
                        try self.code_emitter.write("0");
                    } else if (eql(u8, field_type, "[]const u8") or eql(u8, field_type, "string")) {
                        try self.code_emitter.write("\"\"");
                    } else if (eql(u8, field_type, "bool")) {
                        try self.code_emitter.write("false");
                    } else {
                        try self.code_emitter.write("undefined");
                    }
                    try self.code_emitter.write(" };\n");
                } else {
                    // Struct type: emit with field names
                    try self.code_emitter.write(".{");

                    // Generate values for each field in the branch
                    for (first_branch.payload.fields) |field| {
                        try self.code_emitter.write(" .");
                        try emitter.writeBranchName(self.code_emitter, field.name);
                        try self.code_emitter.write(" = ");

                        if (can_passthrough) {
                            // Passthrough: use input value
                            try self.code_emitter.write("__koru_event_input.");
                            try emitter.writeBranchName(self.code_emitter, field.name);
                        } else if (eql(u8, field.type, "i32")) {
                            try self.code_emitter.write("0");
                        } else if (eql(u8, field.type, "[]const u8") or eql(u8, field.type, "string")) {
                            try self.code_emitter.write("\"\"");
                        } else if (eql(u8, field.type, "bool")) {
                            try self.code_emitter.write("false");
                        } else {
                            try self.code_emitter.write("undefined");
                        }
                        try self.code_emitter.write(",");
                    }

                    try self.code_emitter.write("} };\n");
                }
            } else {
                try self.code_emitter.writeIndent();
                try self.code_emitter.write("return undefined;\n");
            }
        }

        // Close handler function
        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("}\n");

        // Emit variant handlers for every Zig-targeted variant proc. Both the bare
        // handler and handler__<variant> coexist in the backend; call sites dispatch via
        // writeHandlerName which mangles to handler__<variant> when invocation.variant is
        // set or getVariant() returns a registered default. Dead-code elimination drops
        // unused variant bodies. Opaque bodies only need a lazy diagnostic.
        var unresolved = std.StringHashMap(void).init(self.allocator);
        defer unresolved.deinit();
        for (items_to_search) |impl_item| {
            switch (impl_item) {
                .proc_decl => |proc| {
                    // Only emit handlers for variant procs whose target differs from
                    // the default lang. The default-lang proc was already emitted as
                    // the main handler above, so skip it here.
                    if (proc.target) |target| {
                        // WHICH TARGET COUNTS AS "THE DEFAULT" DEPENDS ON THE KIND.
                        // A transform's body executes at Stage C — inside koruc,
                        // which is Zig whatever the user asked for — so `|zig` is
                        // its default and every other tag is an alternate. That is
                        // the axis main.zig's dispatcher already uses
                        // (`comptime_default_lang`, main.zig:2047).
                        //
                        // Testing against `self.lang` here asked the wrong question
                        // for transforms: under `--lang=js` it treated a `|js`
                        // transform proc as the default and skipped emitting it,
                        // while the dispatcher had already written a
                        // `handler__js` branch — so the backend referenced a member
                        // that was never generated and failed to compile. A runtime
                        // proc still keys on self.lang, where the user's target IS
                        // the right axis.
                        const is_transform = annotation_parser.hasPart(event.annotations, "transform");
                        const default_target = if (is_transform) (emitter.proc_targets.primary orelse "") else self.lang;
                        if (eql(u8, target, default_target)) continue;
                        if (emitter.isStdCFacet(event, target)) continue;
                        // Check if this proc matches the event
                        if (proc.path.segments.len != event.path.segments.len) continue;
                        var matches = true;
                        for (proc.path.segments, 0..) |seg, j| {
                            if (!eql(u8, seg, event.path.segments[j])) {
                                matches = false;
                                break;
                            }
                        }
                        if (!matches) continue;

                        if (!is_transform and (emitter.isStandaloneCFacet(event, &proc) or !emitter.proc_targets.runnable(target)) and
                            !eql(u8, target, "english") and !annotation_parser.hasPart(proc.annotations, "template"))
                        {
                            try emitter.emitUnresolvedHandler(self.code_emitter, self.allocator, &unresolved, target, has_effect);
                            continue;
                        }
                        const linked = try emitter.declareLinkedVariant(self.allocator, self.code_emitter, event, &proc);

                        // Emit variant handler. An effect-bearing event's arms are
                        // in scope by bare name inside the body, so a variant
                        // handler needs the SAME `comptime __H: type` parameter and
                        // the same aliases the bare handler binds — it is a
                        // standalone function with no inline-splice site to inherit
                        // them from. Without this an effect arm and a proc variant
                        // could not coexist at all. (370_010)
                        try self.code_emitter.writeIndent();
                        // Test discovery reflects over public declarations. Only
                        // actual callers should demand a runtime implementation.
                        try self.code_emitter.write(if (is_transform) "pub fn " else "fn ");
                        try emitter.writeHandlerName(self.code_emitter, self.allocator, target);
                        if (has_effect) {
                            try self.code_emitter.write("(__koru_event_input: *const @This().Input, comptime __H: type) @This().Output {");
                        } else {
                            try self.code_emitter.write("(__koru_event_input: *const @This().Input) @This().Output {");
                        }
                        try emitter.writeVariantComment(self.code_emitter, target);
                        try self.code_emitter.write("\n");
                        self.code_emitter.indent_level += 1;

                        // Generate implicit input bindings
                        for (event.input.fields) |field| {
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("const ");
                            try emitter.writeBranchName(self.code_emitter, field.name);
                            try self.code_emitter.write(" = __koru_event_input.");
                            try emitter.writeBranchName(self.code_emitter, field.name);
                            try self.code_emitter.write(";\n");
                        }
                        // Yielding-branch aliases, identical to the bare handler's.
                        try self.emitYieldingBranchAliases(event, has_effect);
                        // Suppress unused variable warnings
                        for (event.input.fields) |field| {
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("_ = &");
                            try emitter.writeBranchName(self.code_emitter, field.name);
                            try self.code_emitter.write(";\n");
                        }
                        try self.code_emitter.writeIndent();
                        try self.code_emitter.write("_ = &__koru_event_input;\n");

                        // `[template]` procs are rendered per-invocation and inlined
                        // at call sites (Stage C `template_processor`); this decl-site
                        // handler is never called. Its body is template text (`{% %}`,
                        // `{{ }}`), not valid host code — and when this proc lives in
                        // the stdlib/compiler, no Stage-C pass blanks it before Stage-A
                        // emission. Emit an `unreachable` stub instead of the raw template.
                        // The kind is an ANNOTATION, never a variant tag (ruling 2026-08-16).
                        const is_template_variant = blk: {
                            for (proc.annotations) |ann| {
                                if (eql(u8, ann, "template")) break :blk true;
                            }
                            break :blk false;
                        };
                        if (is_template_variant) {
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("unreachable; // [template] proc — inlined at call sites\n");
                        } else if (eql(u8, target, "english")) {
                            // Documentary variant: the body is prose for
                            // `koruc <file> english`, not host code. Call sites
                            // are already refused (KORU217); the stub keeps an
                            // unselected |english body out of Zig emission, and
                            // fails the build — not the run — if --lang=english
                            // ever selects it.
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("@compileError(\"variant |english is documentary — read the spec with `koruc <file> english`, call a runnable variant instead\");\n");
                        } else if (linked) |foreign| {
                            try foreign.emitCall(self.allocator, self.code_emitter, event);
                        } else if (!is_transform and !emitter.proc_targets.handlesZig(target)) {
                            try emitter.emitUnresolvedVariant(self.code_emitter, self.allocator, target);
                        } else {
                            // `$mod.` -> bare, exactly as the bare handler and the
                            // other two variant-emission paths do. A variant body
                            // is emitted whether or not it is the SELECTED one, so
                            // skipping the rewrite here left `$mod.` verbatim in
                            // every unselected sibling — invalid Zig that fails the
                            // build on a platform whose variant was never chosen.
                            var variant_proc_body: []const u8 = try emitter.rewriteModToBare(self.allocator, proc.body.text);
                            // Rewrite _ = field to _ = &field (see main handler comment)
                            for (event.input.fields) |field| {
                                const discard_old = try std.fmt.allocPrint(self.allocator, "_ = {s}", .{field.name});
                                const discard_new = try std.fmt.allocPrint(self.allocator, "_ = &{s}", .{field.name});
                                variant_proc_body = try replaceIdentifier(self.allocator, variant_proc_body, discard_old, discard_new);
                            }

                            // Emit proc body
                            var indent_buf: [64]u8 = undefined;
                            const indent_str = stackIndentSlice(&indent_buf, self.code_emitter.indent_level);
                            try self.code_emitter.emitReindentedText(variant_proc_body, indent_str);
                            try self.code_emitter.write("\n");
                        }

                        // Close variant handler
                        self.code_emitter.indent_level -= 1;
                        try self.code_emitter.writeIndent();
                        try self.code_emitter.write("}\n");
                    }
                },
                else => {},
            }
        }

        // Emit variant handlers for every subflow with impl_variant set.
        // Mirrors the proc-variant emission above but for Koru-transparent bodies.
        // Each `~event|variant = body` declaration produces a handler__<mangled>
        // function on the tor struct; call sites dispatch via writeHandlerName.
        for (items_to_search) |impl_item| {
            switch (impl_item) {
                .flow => |flow| {
                    if (flow.impl_variant) |variant| {
                        if (flow.impl_of) |impl_path| {
                            if (impl_path.segments.len != event.path.segments.len) continue;
                            var matches = true;
                            for (impl_path.segments, 0..) |seg, j| {
                                if (!eql(u8, seg, event.path.segments[j])) {
                                    matches = false;
                                    break;
                                }
                            }
                            if (!matches) continue;

                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("pub fn ");
                            try emitter.writeHandlerName(self.code_emitter, self.allocator, variant);
                            try self.code_emitter.write("(__koru_event_input: *const @This().Input) @This().Output {\n");
                            self.code_emitter.indent_level += 1;

                            if (flow.location.line > 0) {
                                try self.code_emitter.writeIndent();
                                try self.code_emitter.write("// >>> SUBFLOW: ");
                                try self.code_emitter.write(flow.location.file);
                                try self.code_emitter.write(":");
                                var loc_buf: [32]u8 = undefined;
                                const loc_str = try std.fmt.bufPrint(&loc_buf, "{}", .{flow.location.line});
                                try self.code_emitter.write(loc_str);
                                try self.code_emitter.write("  |");
                                try self.code_emitter.write(variant);
                                try self.code_emitter.write("\n");
                            }

                            // Implicit input bindings (mirrors the main handler)
                            try self.emitInputBindings(event.input.fields, "const", null);
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("_ = &__koru_event_input;\n");

                            // Body emission. Supports the simple single-invocation
                            // shape and the transformed shape (inline_body, e.g. a
                            // comptime print as the variant body). Continuations/
                            // preamble still require factoring the main handler's
                            // body-emission into a shared helper — loud guard below.
                            if (flow.body.continuations.len == 0 and flow.preamble_code == null and flow.inline_body != null) {
                                // Transformed variant body: splice the generated
                                // host code directly, same as the main handler's
                                // transformed-flow path.
                                var vindent_buf: [64]u8 = undefined;
                                try self.code_emitter.emitReindentedText(flow.inline_body.?, stackIndentSlice(&vindent_buf, self.code_emitter.indent_level));
                                try self.code_emitter.write("\n");
                            } else if (flow.body.continuations.len == 0 and flow.preamble_code == null and flow.inline_body == null) {
                                try self.code_emitter.writeIndent();
                                try self.code_emitter.write("_ = ");
                                try writeMangledHandlerPrefix(self.code_emitter, &flow.inv().path, self.main_module_name);
                                try self.code_emitter.write("_event.handler(&.{");
                                var value_ctx = emitter.EmissionContext{
                                    .allocator = self.allocator,
                                    .main_module_name = self.main_module_name,
                                };
                                for (flow.inv().args, 0..) |arg, k| {
                                    if (k > 0) try self.code_emitter.write(", ");
                                    try self.code_emitter.write(" .");
                                    try emitter.writeBranchName(self.code_emitter, arg.name);
                                    try self.code_emitter.write(" = ");
                                    try emitter.emitValue(self.code_emitter, &value_ctx, arg.value);
                                }
                                try self.code_emitter.write(" });\n");
                            } else {
                                try self.code_emitter.writeIndent();
                                try self.code_emitter.write("@compileError(\"variant subflow body has continuations/preamble — emission path not yet implemented\");\n");
                            }

                            self.code_emitter.indent_level -= 1;
                            try self.code_emitter.writeIndent();
                            try self.code_emitter.write("}\n");
                        }
                    }
                },
                else => {},
            }
        }

        // Close the tor struct
        self.code_emitter.indent_level -= 1;
        try self.code_emitter.writeIndent();
        try self.code_emitter.write("};\n");
    }

    /// One `export fn` per entry-module `pub` event, giving the library C
    /// linkage. The wrapper unpacks C parameters into the tor's input record
    /// and calls the handler, so a C caller never sees Koru's shapes.
    ///
    /// Three parameter shapes cross: SCALARS as themselves, TEXT as a pointer
    /// and a length, and a NUMERIC BUFFER as a pointer and a length. The last
    /// two are the same move — C has exactly one way to hand over a run of
    /// values it does not own — and a mutable buffer (`[]f32`) is how the
    /// callee writes back, which is the entire calling convention of every
    /// audio and signal-processing C API.
    ///
    /// Everything else is skipped LOUDLY rather than silently: an event
    /// carrying an unrepresentable parameter, or RETURNING text or a buffer
    /// (one return slot cannot carry both a pointer and a length), gets a
    /// comment in the output naming itself, so a caller who cannot find the
    /// symbol reads why instead of guessing.
    fn emitCAbiExports(self: *VisitorEmitter, items: []const ast.Item) !void {
        const entry = self.main_module_name orelse return;
        try self.code_emitter.write("\n// C ABI exports — `koruc lib`\n");
        for (items) |item| {
            if (item != .event_decl) continue;
            const ev = item.event_decl;
            if (!ev.is_public) continue;
            const mq = ev.path.module_qualifier orelse continue;
            if (!std.mem.eql(u8, mq, entry)) continue;
            if (ev.path.segments.len == 0) continue;
            const raw = ev.path.segments[ev.path.segments.len - 1];

            // Text crosses as POINTER AND LENGTH — two C parameters for one
            // Koru one. It is the only shape C has for a run of bytes it does
            // not own: a bare pointer would demand a NUL that Koru never
            // promises, and a struct-by-value would be an ABI of our own
            // invention no caller could write a header for by hand.
            //
            // A RETURN of text has no such answer — one return slot cannot
            // carry two values — so it is refused BY NAME rather than given an
            // out-parameter convention nobody agreed to.
            var unsupported: ?[]const u8 = null;
            for (ev.input.fields) |f| {
                if (!isCAbiScalar(f.type) and !isCAbiText(f.type) and asCAbiBuffer(f.type) == null) {
                    unsupported = f.type;
                }
            }
            const ret = ev.return_type orelse "void";
            if (unsupported == null and !std.mem.eql(u8, ret, "void") and !isCAbiScalar(ret)) unsupported = ret;
            if (unsupported) |t| {
                const note = try std.fmt.allocPrint(self.allocator, "// `{s}` is not exported: type `{s}` has no single C representation\n", .{ raw, t });
                defer self.allocator.free(note);
                try self.code_emitter.write(note);
                continue;
            }

            const name = try self.allocator.alloc(u8, raw.len);
            defer self.allocator.free(name);
            for (raw, 0..) |c, i| name[i] = if (c == '-') '_' else c;

            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(self.allocator);
            const w = line.writer(self.allocator);
            try w.print("export fn {s}(", .{name});
            var first = true;
            for (ev.input.fields) |f| {
                if (!first) try w.writeAll(", ");
                first = false;
                if (isCAbiText(f.type)) {
                    try w.print("{s}_ptr: [*]const u8, {s}_len: usize", .{ f.name, f.name });
                } else if (asCAbiBuffer(f.type)) |b| {
                    try w.print("{s}_ptr: [*]{s}{s}, {s}_len: usize", .{
                        f.name,
                        if (b.is_const) "const " else "",
                        b.elem,
                        f.name,
                    });
                } else {
                    try w.print("{s}: {s}", .{ f.name, f.type });
                }
            }
            try w.print(") {s} {{\n", .{ret});
            try w.writeAll(if (std.mem.eql(u8, ret, "void")) "    " else "    return ");
            try w.print("main_module.{s}_event.handler(&.{{", .{name});
            for (ev.input.fields, 0..) |f, i| {
                if (i > 0) try w.writeAll(",");
                if (isCAbiText(f.type) or asCAbiBuffer(f.type) != null) {
                    try w.print(" .{s} = {s}_ptr[0..{s}_len]", .{ f.name, f.name, f.name });
                } else {
                    try w.print(" .{s} = {s}", .{ f.name, f.name });
                }
            }
            try w.writeAll(" });\n}\n");
            try self.code_emitter.write(line.items);
        }
    }

    /// Koru's surface text type. A slice, so C sees it as two values.
    fn isCAbiText(t: []const u8) bool {
        return std.mem.eql(u8, t, "string");
    }

    const CAbiBuffer = struct { elem: []const u8, is_const: bool };

    /// A run of NUMBERS crosses C exactly the way a run of bytes does: a
    /// pointer and a length. `[]const f32` becomes `[*]const f32` plus a
    /// `usize`; `[]f32` becomes `[*]f32` plus a `usize` and the callee writes
    /// through it. This is the shape every audio and signal-processing C API
    /// in existence already speaks, so it is not a convention of our own — it
    /// is the one C has.
    ///
    /// `u8` is excluded on purpose: a run of bytes is TEXT, it is spelled
    /// `string` in the surface, and `[]const u8` is refused there outright.
    /// Two spellings reaching one C shape would make the exported header
    /// ambiguous about which one a caller was looking at.
    ///
    /// A buffer RETURN is still refused, for the reason text is: one return
    /// slot cannot carry both a pointer and a length, and inventing an
    /// out-parameter convention nobody agreed to is worse than saying no.
    fn asCAbiBuffer(t: []const u8) ?CAbiBuffer {
        if (!std.mem.startsWith(u8, t, "[]")) return null;
        var rest = t[2..];
        var is_const = false;
        if (std.mem.startsWith(u8, rest, "const ")) {
            is_const = true;
            rest = rest[6..];
        }
        if (std.mem.eql(u8, rest, "u8")) return null;
        if (!isCAbiScalar(rest)) return null;
        return .{ .elem = rest, .is_const = is_const };
    }

    fn isCAbiScalar(t: []const u8) bool {
        const ok = [_][]const u8{ "i64", "i32", "i16", "i8", "u64", "u32", "u16", "u8", "f64", "f32", "bool", "usize", "isize" };
        for (ok) |k| {
            if (std.mem.eql(u8, t, k)) return true;
        }
        return false;
    }

    fn emitModuleHierarchy(
        self: *VisitorEmitter,
        modules: []*const ast.ModuleDecl,
        module_annotations: []const []const u8,
    ) !void {
        if (modules.len == 0) {
            return;
        }

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();

        const arena_allocator = arena.allocator();
        var root = try ModuleNode.init(arena_allocator, "");

        for (modules) |module| {
            var current = &root;
            var splitter = std.mem.splitScalar(u8, module.logical_name, '.');

            while (splitter.next()) |segment| {
                current = try current.getOrCreateChild(arena_allocator, segment);
            }

            try current.modules.append(current.allocator, module);
        }

        // Host lines an ANCESTOR module already emitted, as a stack pushed on
        // the way down and truncated on the way out. See `hostLineIsShadowable`.
        var ancestor_host_lines: std.ArrayList([]const u8) = .empty;
        defer ancestor_host_lines.deinit(self.allocator);

        for (root.children.items) |child| {
            try self.emitModuleNode(child, 1, module_annotations, &ancestor_host_lines);
        }
    }

    /// Whether a host line an ancestor module already emitted may be dropped
    /// from a nested module rather than emitted again.
    ///
    /// ZIG CONTAINERS DO NOT SHADOW. A declaration in a nested struct that an
    /// enclosing struct also declares is not an override — referencing the name
    /// from inside is `error: ambiguous reference`. But every Koru file writes
    /// its own `const std = @import("std")`, and a submodule is emitted INSIDE
    /// its parent's struct (`mylib.helper` → `koru_mylib.koru_helper`), so a
    /// package whose index and sibling both use the host language could not
    /// compile at all.
    ///
    /// Only a single-line `const <name> = <path>;` qualifies, where <path> is a
    /// pure navigation expression — `@import("std")`, `std.posix`,
    /// `@import("std").mem` — and nothing else. Such a line binds a name to a
    /// namespace, so a byte-identical one in an ancestor names the identical
    /// thing and letting the reference resolve outward is a no-op. Nothing else
    /// is safe to drop:
    ///   - `var` — two same-named `var`s are two distinct pieces of state, and
    ///     collapsing them would silently make the modules share storage.
    ///   - a `const` with any other initializer — a call, an operator, a literal
    ///     can all mean something different in the inner scope.
    ///   - a multi-line blob — a proc body reaches the emitter as one host line
    ///     and can legitimately repeat verbatim, so matching on it would delete
    ///     real code (measured: two identical `const cloned = …` statements in
    ///     one stdlib body, the second one dropped).
    /// Everything else still collides, loudly, which is the right outcome until
    /// the emitter mangles per-module names.
    ///
    /// The head of the path resolving differently in the inner scope is the one
    /// way this could lie, and it cannot happen here: that would require the
    /// inner module to redeclare the head itself, and a redeclaration that is
    /// NOT byte-identical is never dropped — it still collides, loudly.
    fn hostLineIsShadowable(content: []const u8) bool {
        const trimmed = std.mem.trim(u8, content, " \t\r\n");
        if (!std.mem.startsWith(u8, trimmed, "const ")) return false;
        if (std.mem.indexOfScalar(u8, trimmed, '\n') != null) return false;
        if (!std.mem.endsWith(u8, trimmed, ";")) return false;

        const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse return false;
        // A declared type (`const x: T = …`) means the author cared about more
        // than the alias; leave it alone.
        if (std.mem.indexOfScalar(u8, trimmed["const ".len..eq], ':') != null) return false;

        var rhs = std.mem.trim(u8, trimmed[eq + 1 .. trimmed.len - 1], " \t");
        if (std.mem.startsWith(u8, rhs, "@import(")) {
            const close = std.mem.indexOfScalar(u8, rhs, ')') orelse return false;
            rhs = rhs[close + 1 ..];
        } else {
            const head_len = identifierLen(rhs);
            if (head_len == 0) return false;
            rhs = rhs[head_len..];
        }
        // Whatever remains must be a chain of `.field` and nothing else.
        while (rhs.len > 0) {
            if (rhs[0] != '.') return false;
            const seg = identifierLen(rhs[1..]);
            if (seg == 0) return false;
            rhs = rhs[1 + seg ..];
        }
        return true;
    }

    fn identifierLen(s: []const u8) usize {
        var i: usize = 0;
        while (i < s.len) : (i += 1) {
            const c = s[i];
            const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_' or
                (i > 0 and c >= '0' and c <= '9');
            if (!ok) break;
        }
        return i;
    }

    /// Dedup key for a named module-level decl — null for items that carry
    /// no name or emit nothing (flows, taps, impls).
    fn moduleDeclKey(allocator: std.mem.Allocator, item: *const ast.Item) ?[]const u8 {
        var path: ?*const ast.DottedPath = null;
        var kind: []const u8 = "";
        switch (item.*) {
            .event_decl => |*e| {
                path = &e.path;
                kind = "e";
            },
            .proc_decl => |*p| {
                path = &p.path;
                kind = if (p.target) |t| t else "p";
            },
            else => return null,
        }
        var key = std.ArrayList(u8).empty;
        key.appendSlice(allocator, kind) catch return null;
        key.append(allocator, ':') catch return null;
        for (path.?.segments) |seg| {
            key.appendSlice(allocator, seg) catch return null;
            key.append(allocator, '.') catch return null;
        }
        return key.items;
    }

    fn emitModuleNode(
        self: *VisitorEmitter,
        node: *ModuleNode,
        depth: usize,
        module_annotations: []const []const u8,
        ancestor_host_lines: *std.ArrayList([]const u8),
    ) !void {
        // Top-level modules (depth==1) are siblings to main_module, so no indent
        // Nested modules (depth>1) get indented
        if (depth > 1) {
            try self.writeIndent(depth - 1);
        }
        try self.code_emitter.write("pub const ");
        // Phase-controlled wrapper prefix (see codegen_utils.koruWrapperPrefix).
        // Phase 1: only depth==1 (top-level sibling to main_module) gets "koru_".
        // Escape the FULL prefixed name, not just the segment: "switch" would
        // otherwise lower to "koru_@\"switch\"", which Zig rejects because an
        // @\"...\" identifier cannot be glued to a prefix with an underscore.
        const koru_prefix = codegen_utils.koruWrapperPrefix(depth == 1);
        var full_name_buf: [280]u8 = undefined;
        // Same claimed-ident mangle as the reference side (writeModulePath /
        // buildKoruModulePath): a segment whose koru_-prefixed spelling is
        // already bound by a host decl in the emitted containers emits with a
        // trailing underscore, or every same-name reference goes ambiguous.
        const full_name = codegen_utils.moduleSegmentSpelling(&full_name_buf, koru_prefix, node.name);
        if (codegen_utils.needsEscaping(full_name)) {
            try self.code_emitter.write("@\"");
            try self.code_emitter.write(full_name);
            try self.code_emitter.write("\"");
        } else {
            try self.code_emitter.write(full_name);
        }
        try self.code_emitter.write(" = struct {\n");

        // Increase indent level for module contents
        self.code_emitter.indent_level = @intCast(depth);

        // Emit module's own imports and host lines first
        // CRITICAL: If we're emitting this module at all, emit ALL its contents
        // Don't filter individual host lines - the module itself was already filtered
        // This node's own alias lines, staged here and pushed onto the ancestor
        // stack only AFTER the loop: a module may legitimately repeat a line and
        // must not suppress itself — only a STRICT ancestor suppresses.
        const ancestor_mark = ancestor_host_lines.items.len;
        var own_aliases: std.ArrayList([]const u8) = .empty;
        defer own_aliases.deinit(self.allocator);

        // A module reached through facet companions (`.kz` + `.kcs`) arrives
        // as one ModuleDecl PER FILE with the items already merged — every
        // copy carries the same decls. Emit each once per node.
        var seen_decls = std.StringHashMap(void).init(self.allocator);
        defer seen_decls.deinit();

        for (node.modules.items) |module| {
            for (module.items) |*module_item| {
                // Only emit host lines (including imports) at module level
                if (module_item.* == .host_line) {
                    const line = module_item.host_line;
                    // Route by host language: skip lines whose host isn't Zig
                    // (e.g. a `.kjs` facet of a contract-split module).
                    // Synthesized lines (`file == "generated"`) pass through.
                    if (!hostLineRoutesToZig(line.location.file)) continue;
                    // An enclosing module already declared exactly this — see
                    // hostLineIsShadowable for why re-emitting it is a Zig
                    // compile error and why dropping it is not.
                    if (hostLineIsShadowable(line.content)) {
                        var shadowed = false;
                        for (ancestor_host_lines.items) |seen| {
                            if (std.mem.eql(u8, seen, line.content)) {
                                shadowed = true;
                                break;
                            }
                        }
                        if (shadowed) continue;
                        try own_aliases.append(self.allocator, line.content);
                    }
                    // Emit ALL remaining host lines from the module without filtering
                    // If the module shouldn't be emitted, it wouldn't be in the tree at all
                    // `$mod.` strips to bare, as at the main-module site
                    // above — a host line lands inside its own module's
                    // container either way (400_189).
                    const host_body = try emitter.rewriteModToBare(self.allocator, line.content);
                    try emitter.emitHostLine(self.code_emitter, host_body);
                    self.allocator.free(host_body);
                }
            }
        }
        try ancestor_host_lines.appendSlice(self.allocator, own_aliases.items);

        // Then emit other items (events, procs, etc)
        for (node.modules.items) |module| {
            // Track current module name and Zig prefix for variant registry lookups
            const prev_module_name = self.current_module_name;
            const prev_module_prefix = self.current_module_prefix;
            self.current_module_name = module.logical_name;
            // Module-local-first emission: while this module's items emit, its
            // own host-type declarations license and name its bare spellings
            // (emitter_helpers.current_writer_module).
            const prev_writer_module = emitter.current_writer_module;
            emitter.current_writer_module = module.logical_name;
            // Build Zig path prefix: "orisha" → "koru_orisha", "std.build" → "koru_std.build"
            // Centralized via codegen_utils so Phase 2 (prefix-every-segment) flips here too.
            const prefix: ?[]const u8 = codegen_utils.buildKoruModulePath(self.allocator, module.logical_name) catch null;
            self.current_module_prefix = prefix;
            defer {
                self.current_module_name = prev_module_name;
                self.current_module_prefix = prev_module_prefix;
                emitter.current_writer_module = prev_writer_module;
                if (prefix) |p| self.allocator.free(p);
            }

            for (module.items) |*module_item| {
                // Skip host lines - already emitted above
                if (module_item.* != .host_line) {
                    if (moduleDeclKey(self.allocator, module_item)) |key| {
                        const gop = try seen_decls.getOrPut(key);
                        if (gop.found_existing) continue;
                    }
                    // Use the module's OWN annotations, not the top-level file's annotations
                    // This is critical for [comptime|runtime] modules like std.io
                    // NOTE: module.items is used for scoped implementation search
                    // EmissionContext.ast_items is set to all_items for event declaration lookup
                    try self.visitItem(module_item, module.annotations, module.items);
                }
            }
        }

        for (node.children.items) |child| {
            try self.emitModuleNode(child, depth + 1, module_annotations, ancestor_host_lines);
        }

        // Leaving this module: its own host lines stop being ancestors, so a
        // SIBLING module further along still emits its own `const std`.
        ancestor_host_lines.shrinkRetainingCapacity(ancestor_mark);

        // Note: Tap functions are emitted at main_module level, not inside modules
        // (even if defined in a module file, they're universal observers)

        // Reset indent for closing brace
        // Top-level modules (depth==1) are siblings, so no indent
        if (depth > 1) {
            self.code_emitter.indent_level = @intCast(depth - 1);
            try self.code_emitter.writeIndent();
        } else {
            self.code_emitter.indent_level = 0;
        }
        try self.code_emitter.write("};\n");
    }

    fn writeIndent(self: *VisitorEmitter, depth: usize) !void {
        for (0..depth) |_| {
            try self.code_emitter.write("    ");
        }
    }

    fn findEventDeclInItems(
        self: *VisitorEmitter,
        items: []const ast.Item,
        path: *const ast.DottedPath,
    ) ?*const ast.EventDecl {
        return self.findEventDeclInItemsWithModule(items, path, null);
    }

    fn findEventDeclInItemsWithModule(
        self: *VisitorEmitter,
        items: []const ast.Item,
        path: *const ast.DottedPath,
        current_module: ?[]const u8,
    ) ?*const ast.EventDecl {
        // LOCAL-FIRST: scan this level's own event decls before recursing
        // into imported modules. An unqualified name that the current level
        // declares resolves locally — an imported module's same-named event
        // must not capture it just because the import appears earlier in the
        // item list (the 120_002 name-priority rule).
        for (items) |*item| {
            switch (item.*) {
                .event_decl => |*event| {
                    if (self.pathsEqualWithModule(&event.path, path, current_module)) {
                        log.debug("DEBUG findEventDeclInItemsWithModule: FOUND EVENT! Annotations: {}\n", .{event.annotations.len});
                        for (event.annotations) |ann| {
                            log.debug("  - '{s}'\n", .{ann});
                        }
                        return event;
                    }
                },
                else => {},
            }
        }
        for (items) |*item| {
            switch (item.*) {
                .module_decl => |*module| {
                    log.debug("DEBUG: Recursing into module '{s}'\n", .{module.logical_name});
                    // Pass the module's logical_name as context when recursing
                    if (self.findEventDeclInItemsWithModule(module.items, path, module.logical_name)) |found| {
                        log.debug("DEBUG findEventDeclInItemsWithModule: Returning found event from module '{s}', annotations: {}\n", .{ module.logical_name, found.annotations.len });
                        return found;
                    }
                },
                else => {},
            }
        }

        return null;
    }

    /// Check if an event has a corresponding proc handler in the AST.
    /// Events like template:define have no proc (handled by the comptime backend),
    /// while events like setup in 210_056 have a proc that needs Zig emission.
    fn eventHasProcHandler(
        self: *VisitorEmitter,
        event_path: *const ast.DottedPath,
    ) bool {
        return self.findProcInItems(self.all_items, event_path, null);
    }

    /// Scalar kinds the thunk boundary marshals this rung. Anything else
    /// keeps the event OUT of the table — the walker's "not in the thunk
    /// table" wall then names it, loudly, at the call site.
    const ThunkScalar = enum { int, float, boolean, string };

    fn thunkScalarOfType(type_text: []const u8) ?ThunkScalar {
        const t = std.mem.trim(u8, type_text, " ");
        if (std.mem.eql(u8, t, "bool")) return .boolean;
        if (std.mem.eql(u8, t, "f64") or std.mem.eql(u8, t, "f32")) return .float;
        if (std.mem.eql(u8, t, "[]const u8") or std.mem.eql(u8, t, "string")) return .string;
        const ints = [_][]const u8{ "i64", "i32", "i16", "i8", "u64", "u32", "u16", "u8", "usize", "isize" };
        for (ints) |it| {
            if (std.mem.eql(u8, t, it)) return .int;
        }
        return null;
    }

    /// True when every input field and every branch payload of `decl` fits
    /// the rung's thunk boundary: scalar params, branches carrying zero or
    /// one scalar field, no Source params. A scalar `-> T` return is
    /// thunkable — the thunk captures it as the tagless payload.
    fn eventIsThunkable(decl: *const ast.EventDecl) bool {
        if (decl.return_type) |rt| {
            if (thunkScalarOfType(rt) == null) return false;
        }
        for (decl.input.fields) |field| {
            if (field.is_source or field.is_file) return false;
            if (thunkScalarOfType(field.type) == null) return false;
        }
        for (decl.branches) |branch| {
            if (branch.kind != .terminal) return false;
            if (branch.payload.fields.len > 1) return false;
            if (branch.payload.fields.len == 1 and thunkScalarOfType(branch.payload.fields[0].type) == null) return false;
        }
        return true;
    }

    /// Collect the events REACHABLE from interpreter-consumable flows: their
    /// head invocations, everything invoked in their continuation trees, and
    /// — transitively — the bodies of subflow implementations they call.
    /// The thunk table is restricted to this set on purpose: taking &handler
    /// for an event forces Zig to analyze its proc body, and an ill-typed
    /// handler nobody calls at comptime must stay lazily unanalyzed (exactly
    /// as it is for runtime emission) rather than break Stage B.
    fn collectComptimeReachableEvents(self: *VisitorEmitter, set: *std.StringHashMapUnmanaged(void)) !void {
        for (self.all_items) |*item| {
            if (item.* != .flow) continue;
            const flow = &item.flow;
            if (comptime_eval.flowIsInterpreterConsumable(self.all_items, flow) == null) continue;
            try self.collectInvokedEvents(&flow.body, set);
        }
    }

    fn collectInvokedEvents(self: *VisitorEmitter, cont: *const ast.Continuation, set: *std.StringHashMapUnmanaged(void)) !void {
        if (cont.node) |node| {
            const inv: ?*const ast.Invocation = switch (node) {
                .invocation => |*i| i,
                .label_with_invocation => |*lwi| &lwi.invocation,
                else => null,
            };
            if (inv) |i| {
                const name = i.path.segments[i.path.segments.len - 1];
                if (!set.contains(name)) {
                    set.put(self.allocator, name, {}) catch return error.OutOfMemory;
                    if (comptime_eval.findSubflowImpl(self.all_items, &i.path)) |sub| {
                        try self.collectInvokedEvents(&sub.body, set);
                    }
                }
            }
        }
        for (cont.continuations) |*child| {
            try self.collectInvokedEvents(child, set);
        }
    }

    /// THE THUNK LAW, generated (docs/comptime_core_ast_inventory.md §6a):
    /// for each main-module [comptime] event with a proc handler that is
    /// REACHABLE from an interpreter-consumable flow, emit a wrapper
    /// marshalling interpreter Values ↔ the compiled handler's Input/Output
    /// structs, plus the `koru_comptime_thunks` table the fold-comptime pass
    /// hands to the walker. Module-nested events are a later rung (the table
    /// is additive; absence only narrows what comptime code can call).
    fn emitComptimeThunkTable(self: *VisitorEmitter) !void {
        var reachable: std.StringHashMapUnmanaged(void) = .{};
        defer reachable.deinit(self.allocator);
        try self.collectComptimeReachableEvents(&reachable);
        if (reachable.count() == 0) return;

        var thunked = std.ArrayList(*const ast.EventDecl).initCapacity(self.allocator, 8) catch return error.OutOfMemory;
        defer thunked.deinit(self.allocator);
        for (self.all_items) |*item| {
            if (item.* != .event_decl) continue;
            const decl = &item.event_decl;
            if (!reachable.contains(decl.path.segments[decl.path.segments.len - 1])) continue;
            if (!annotation_parser.hasPart(decl.annotations, "comptime")) continue;
            if (!self.eventHasProcHandler(&decl.path)) continue;
            if (!eventIsThunkable(decl)) continue;
            thunked.append(self.allocator, decl) catch return error.OutOfMemory;
        }
        if (thunked.items.len == 0) return;

        try self.code_emitter.write("\n// THE THUNK LAW: comptime-callable events, compiled natively at Stage B,\n");
        try self.code_emitter.write("// dispatched by the Stage C interpreter through koru_comptime_thunks.\n");
        try self.code_emitter.write("const __koru_ce = @import(\"comptime_eval\");\n");

        for (thunked.items) |decl| {
            const name = decl.path.segments[decl.path.segments.len - 1];
            var buf = std.ArrayList(u8).initCapacity(self.allocator, 1024) catch return error.OutOfMemory;
            defer buf.deinit(self.allocator);
            const w = buf.writer(self.allocator);

            w.print("fn __koru_thunk_{s}(__alloc: @import(\"std\").mem.Allocator, __args: []const __koru_ce.ArgValue) __koru_ce.EvalError!__koru_ce.ThunkResult {{\n", .{name}) catch return error.OutOfMemory;
            w.writeAll("    _ = __alloc;\n") catch return error.OutOfMemory;
            if (decl.input.fields.len == 0) {
                w.writeAll("    if (__args.len != 0) return error.UnknownField;\n") catch return error.OutOfMemory;
                w.print("    const __input: main_module.{s}_event.Input = .{{}};\n", .{name}) catch return error.OutOfMemory;
            } else {
                w.print("    var __input: main_module.{s}_event.Input = undefined;\n", .{name}) catch return error.OutOfMemory;
                w.writeAll("    var __bound: usize = 0;\n") catch return error.OutOfMemory;
                w.writeAll("    for (__args) |__a| {\n") catch return error.OutOfMemory;
                for (decl.input.fields) |field| {
                    const kind = thunkScalarOfType(field.type).?;
                    w.print("        if (@import(\"std\").mem.eql(u8, __a.name, \"{s}\")) {{\n", .{field.name}) catch return error.OutOfMemory;
                    switch (kind) {
                        .int => w.print("            __input.{s} = switch (__a.value) {{ .int => |__v| @intCast(__v), else => return error.TypeMismatch }};\n", .{field.name}) catch return error.OutOfMemory,
                        .float => w.print("            __input.{s} = switch (__a.value) {{ .float => |__v| @floatCast(__v), .int => |__v| @floatFromInt(__v), else => return error.TypeMismatch }};\n", .{field.name}) catch return error.OutOfMemory,
                        .boolean => w.print("            __input.{s} = switch (__a.value) {{ .boolean => |__v| __v, else => return error.TypeMismatch }};\n", .{field.name}) catch return error.OutOfMemory,
                        .string => w.print("            __input.{s} = switch (__a.value) {{ .string => |__v| __v, else => return error.TypeMismatch }};\n", .{field.name}) catch return error.OutOfMemory,
                    }
                    w.writeAll("            __bound += 1;\n            continue;\n        }\n") catch return error.OutOfMemory;
                }
                w.writeAll("        return error.UnknownField;\n    }\n") catch return error.OutOfMemory;
                w.print("    if (__bound != {d}) return error.UnknownField;\n", .{decl.input.fields.len}) catch return error.OutOfMemory;
            }

            if (decl.branches.len == 0) {
                if (decl.return_type) |rt| {
                    // `-> T` bare return: capture it as the tagless payload —
                    // the walker's bare-return convention binds it at the
                    // call site's single named arm.
                    const kind = thunkScalarOfType(rt).?;
                    const ctor = switch (kind) {
                        .int => ".{ .int = @intCast(__ret) }",
                        .float => ".{ .float = @floatCast(__ret) }",
                        .boolean => ".{ .boolean = __ret }",
                        .string => ".{ .string = __ret }",
                    };
                    w.print("    const __ret = main_module.{s}_event.handler(&__input);\n", .{name}) catch return error.OutOfMemory;
                    w.print("    return .{{ .payload = {s} }};\n", .{ctor}) catch return error.OutOfMemory;
                } else {
                    // Void handler: side effects only (comptime print, IO).
                    w.print("    main_module.{s}_event.handler(&__input);\n", .{name}) catch return error.OutOfMemory;
                    w.writeAll("    return .{};\n") catch return error.OutOfMemory;
                }
            } else {
                w.print("    const __out = main_module.{s}_event.handler(&__input);\n", .{name}) catch return error.OutOfMemory;
                w.writeAll("    switch (__out) {\n") catch return error.OutOfMemory;
                for (decl.branches) |branch| {
                    if (branch.payload.fields.len == 0) {
                        w.print("        .{s} => return .{{ .branch = \"{s}\", .payload = null }},\n", .{ branch.name, branch.name }) catch return error.OutOfMemory;
                    } else {
                        const kind = thunkScalarOfType(branch.payload.fields[0].type).?;
                        const ctor = switch (kind) {
                            .int => ".{ .int = @intCast(__v) }",
                            .float => ".{ .float = @floatCast(__v) }",
                            .boolean => ".{ .boolean = __v }",
                            .string => ".{ .string = __v }",
                        };
                        w.print("        .{s} => |__v| return .{{ .branch = \"{s}\", .payload = {s} }},\n", .{ branch.name, branch.name, ctor }) catch return error.OutOfMemory;
                    }
                }
                w.writeAll("    }\n") catch return error.OutOfMemory;
            }
            w.writeAll("}\n") catch return error.OutOfMemory;
            try self.code_emitter.write(buf.items);
        }

        try self.code_emitter.write("pub const koru_comptime_thunks = [_]__koru_ce.Thunk{\n");
        for (thunked.items) |decl| {
            const name = decl.path.segments[decl.path.segments.len - 1];
            var line = std.ArrayList(u8).initCapacity(self.allocator, 128) catch return error.OutOfMemory;
            defer line.deinit(self.allocator);
            line.writer(self.allocator).print("    .{{ .event_name = \"{s}\", .call = &__koru_thunk_{s} }},\n", .{ name, name }) catch return error.OutOfMemory;
            try self.code_emitter.write(line.items);
        }
        try self.code_emitter.write("};\n");
    }

    fn findProcInItems(
        self: *VisitorEmitter,
        items: []const ast.Item,
        event_path: *const ast.DottedPath,
        current_module: ?[]const u8,
    ) bool {
        for (items) |item| {
            switch (item) {
                .proc_decl => |proc| {
                    if (self.pathsEqualWithModule(&proc.path, event_path, current_module)) {
                        return true;
                    }
                },
                .module_decl => |module| {
                    if (self.findProcInItems(module.items, event_path, module.logical_name)) {
                        return true;
                    }
                },
                else => {},
            }
        }
        return false;
    }

    // Pair short, straight-line recurrences carrying multiple changing
    // floating-point values. Only a scheduling hint: the existing self-loop
    // decision establishes tail position and each copy retains its own exit.
    fn pairFloatRecurrence(self: *VisitorEmitter, event: *const ast.EventDecl, flow: *const ast.Flow) bool {
        if (event.return_type == null or event.input.fields.len > 8 or flow.body.continuations.len != 2) return false;
        const head = flow.inv().path.segments;
        if (head.len != 1 or !std.mem.eql(u8, head[0], "if")) return false;
        var budget: usize = 16;
        var paired = false;
        for (flow.body.continuations) |*arm| {
            var step = arm;
            while (true) {
                if (step.kind != .terminal or step.condition != null or step.condition_expr != null) return false;
                const node = &(step.node orelse return false);
                if (node.* == .expression and step.continuations.len == 0) break;
                if (node.* == .branch_constructor) {
                    if (!node.branch_constructor.is_bare_return or step.continuations.len != 0) return false;
                    break;
                }
                if (budget == 0 or node.* != .invocation or step.continuations.len != 1) return false;
                budget -= 1;
                const inv = &node.invocation;
                if (inv.annotations.len != 0) return false;
                if (self.pathsEqual(&inv.path, &event.path)) {
                    if (paired) return false;
                    var changed: usize = 0;
                    for (event.input.fields) |f| {
                        if (!std.mem.eql(u8, f.type, "f64") and !std.mem.eql(u8, f.type, "f32")) continue;
                        for (inv.args) |arg| {
                            if (!std.mem.eql(u8, arg.name, f.name)) continue;
                            if (!std.mem.eql(u8, arg.value, f.name)) changed += 1;
                            break;
                        }
                    }
                    if (changed < 2) return false;
                    paired = true;
                }
                step = &step.continuations[0];
            }
        }
        return paired;
    }

    fn pathsEqual(self: *VisitorEmitter, a: *const ast.DottedPath, b: *const ast.DottedPath) bool {
        _ = self;
        const a_has_module = a.module_qualifier != null;
        const b_has_module = b.module_qualifier != null;
        if (a_has_module != b_has_module) {
            return false;
        }

        if (a_has_module) {
            const mq_a = a.module_qualifier.?;
            const mq_b = b.module_qualifier.?;
            if (!std.mem.eql(u8, mq_a, mq_b)) {
                return false;
            }
        }

        if (a.segments.len != b.segments.len) {
            return false;
        }

        for (a.segments, 0..) |segment, idx| {
            if (!std.mem.eql(u8, segment, b.segments[idx])) {
                return false;
            }
        }

        return true;
    }

    fn qualifierSuffixMatch(long: []const u8, short: []const u8) bool {
        if (long.len <= short.len) return false;
        if (!std.mem.endsWith(u8, long, short)) return false;

        const prefix_idx = long.len - short.len - 1;
        const separator = long[prefix_idx];
        return separator == '.' or separator == ':';
    }

    fn moduleQualifiersMatch(a: []const u8, b: []const u8) bool {
        if (std.mem.eql(u8, a, b)) return true;
        return qualifierSuffixMatch(a, b) or qualifierSuffixMatch(b, a);
    }

    fn pathsEqualWithModule(self: *VisitorEmitter, a: *const ast.DottedPath, b: *const ast.DottedPath, current_module: ?[]const u8) bool {
        const a_has_module = a.module_qualifier != null;
        const b_has_module = b.module_qualifier != null;

        log.debug("DEBUG pathsEqualWithModule:\n", .{});
        log.debug("  a: module={s} segments=", .{if (a.module_qualifier) |m| m else "null"});
        for (a.segments) |s| log.debug("{s}.", .{s});
        log.debug("\n  b: module={s} segments=", .{if (b.module_qualifier) |m| m else "null"});
        for (b.segments) |s| log.debug("{s}.", .{s});
        log.debug("\n  current_module={s}\n", .{if (current_module) |m| m else "null"});

        // Case 1: Both have module qualifiers - they must match
        if (a_has_module and b_has_module) {
            const mq_a = a.module_qualifier.?;
            const mq_b = b.module_qualifier.?;
            if (!moduleQualifiersMatch(mq_a, mq_b)) {
                log.debug("  -> MISMATCH (both have modules, don't match)\n", .{});
                return false;
            }
        }
        // Case 2: One has module qualifier, other doesn't - check if we're inside a matching module
        else if (a_has_module != b_has_module) {
            // Determine which path has the module_qualifier
            const module_qual = if (a_has_module) a.module_qualifier.? else b.module_qualifier.?;

            // Get the effective current module:
            // - If current_module is set, use it (we're inside a module_decl)
            // - If current_module is null, use main_module_name (we're in the main module)
            const effective_module = current_module orelse self.main_module_name;

            // If we can't determine the module context, paths don't match
            if (effective_module == null) {
                log.debug("  -> MISMATCH (one has module, can't determine context)\n", .{});
                return false;
            }

            // Check if effective module matches the module_qualifier
            if (!moduleQualifiersMatch(effective_module.?, module_qual)) {
                log.debug("  -> MISMATCH (effective_module '{s}' doesn't match module_qual '{s}')\n", .{ effective_module.?, module_qual });
                return false;
            }

            // Module context matches! Continue to check segments
            log.debug("  -> Module context matches (effective='{s}', qual='{s}'), checking segments...\n", .{ effective_module.?, module_qual });
        }

        // Check segments match
        if (a.segments.len != b.segments.len) {
            log.debug("  -> MISMATCH (segment lengths differ: {} vs {})\n", .{ a.segments.len, b.segments.len });
            return false;
        }

        for (a.segments, 0..) |segment, idx| {
            if (!std.mem.eql(u8, segment, b.segments[idx])) {
                log.debug("  -> MISMATCH (segment {} differs: '{s}' vs '{s}')\n", .{ idx, segment, b.segments[idx] });
                return false;
            }
        }

        log.debug("  -> MATCH! Returning TRUE\n", .{});
        return true;
    }

    /// Check if a flow invokes an event with comptime parameters (Source/Program)
    /// OR an event with ~[comptime] or ~[norun] annotations
    /// Flows that invoke comptime events are implicitly comptime themselves
    fn flowInvokesComptimeEvent(self: *VisitorEmitter, flow: *const ast.Flow, items: []const ast.Item) bool {
        _ = items; // Unused - we search in self.all_items instead

        log.debug("=== flowInvokesComptimeEvent DEBUG ===\n", .{});
        log.debug("  all_items.len = {}\n", .{self.all_items.len});

        // DEBUG: List all modules in all_items and their events
        for (self.all_items) |item| {
            if (item == .module_decl) {
                log.debug("  Module in all_items: '{s}' with {} items\n", .{ item.module_decl.logical_name, item.module_decl.items.len });
                if (std.mem.eql(u8, item.module_decl.logical_name, "std.package")) {
                    log.debug("    std.package contents:\n", .{});
                    for (item.module_decl.items) |mod_item| {
                        switch (mod_item) {
                            .event_decl => |evt| {
                                log.debug("      Event:", .{});
                                for (evt.path.segments) |seg| {
                                    log.debug(" {s}", .{seg});
                                }
                                log.debug(" [annotations: {}]\n", .{evt.annotations.len});
                            },
                            else => {},
                        }
                    }
                }
            }
        }

        // Build the canonical event name for registry lookup
        // Format: "module:event" or just "event" for unqualified
        var event_name_buf: [256]u8 = undefined;
        var pos: usize = 0;

        pos = flow.inv().path.writeQualified(&event_name_buf, pos);
        const event_name = event_name_buf[0..pos];
        log.debug("  Looking for event: '{s}' in mode={s}\n", .{ event_name, @tagName(self.emit_mode) });

        // CRITICAL: Check the current AST being emitted FIRST (it may have been transformed!)
        // self.all_items contains the actual AST we're emitting (potentially transformed)
        // TypeRegistry contains the ORIGINAL frontend AST before transformations
        log.debug("  Checking current AST for event: '{s}'\n", .{event_name});
        const event_decl = self.findEventDeclInItems(self.all_items, &flow.inv().path);
        log.debug("  AST event lookup result for '{s}': {}\n", .{ event_name, event_decl != null });

        if (event_decl) |decl| {
            // Found event in current AST - check its parameters and annotations directly
            log.debug("  Found event '{s}' in AST, module: '{s}'\n", .{ event_name, decl.module });
            log.debug("  Event path segments:", .{});
            for (decl.path.segments) |seg| {
                log.debug(" {s}", .{seg});
            }
            log.debug("\n", .{});

            // A `Program`-typed param (metacircular compiler AST) is genuinely
            // comptime. `Expression`/`Source` are NOT — they are captured
            // strings that can lower to runtime code, so comptime-ness for them
            // is decided by the explicit annotation below.
            for (decl.input.fields) |field| {
                if (std.mem.indexOf(u8, field.type, "Program") != null) {
                    log.debug("  Event has Program (comptime) parameter: {s}\n", .{field.name});
                    return true;
                }
            }

            // Check for comptime or norun annotations
            log.debug("  Event '{s}' annotations array length: {}\n", .{ event_name, decl.annotations.len });
            for (decl.annotations) |ann| {
                log.debug("    annotation: '{s}'\n", .{ann});
            }
            const has_comptime = annotation_parser.hasPart(decl.annotations, "comptime");
            const has_norun = annotation_parser.hasPart(decl.annotations, "norun");
            log.debug("  has_comptime={} has_norun={}\n", .{ has_comptime, has_norun });

            if (has_comptime or has_norun) {
                // A `[template]` proc is the one comptime event whose body is
                // NOT produced here: it is rendered per-invocation by the
                // backend's per-call pass. A comptime_flowN would be emitted
                // from the UNRENDERED AST and executed at Stage-C comptime —
                // reaching the decl-site unreachable stub. Such a flow belongs
                // in the RUNTIME emission, where the render already spliced
                // its body. (340_013; ruling 2026-08-16.)
                if (self.eventHasTemplateProc(&decl.path)) {
                    log.debug("  Returning FALSE - event is a [template] proc\n", .{});
                    return false;
                }
                log.debug("  Returning TRUE from AST check\n", .{});
                return true; // Event is comptime-only (should not be emitted to runtime)
            }

            // Event in AST is runtime (no Source params, no comptime annotations)
            log.debug("  Returning FALSE - AST event is runtime\n", .{});
            return false;
        }

        // Event not in current AST - fall back to TypeRegistry (for imported events)
        log.debug("  Event not in current AST, checking TypeRegistry\n", .{});
        const event_type = self.type_registry.getEventType(event_name);
        log.debug("  TypeRegistry lookup result: {}\n", .{event_type != null});

        if (event_type == null) {
            // Event not found in AST or TypeRegistry. This could be:
            // 1. A typo in the event name
            // 2. A missing import
            // 3. An event that will be generated by a derive handler at backend compile time
            //
            // For case 3 (derive-generated events), the backend's run_pass() will create the event
            // before final code generation. Return false to treat as a runtime event.
            log.debug("  Event '{s}' not in AST/TypeRegistry - may be derive-generated\n", .{event_name});

            return false;
        }

        const event = event_type.?;

        // Check if the tor has comptime parameters by examining input_shape.
        // Only `Program` counts — `Source`/`Expression` carry captured text
        // and emit at runtime like any other param.
        if (event.input_shape) |shape| {
            for (shape.fields) |field| {
                if (std.mem.indexOf(u8, field.type, "Program") != null) {
                    log.debug("  TypeRegistry event has comptime parameter\n", .{});
                    return true;
                }
            }
        }

        // TypeRegistry event doesn't have comptime parameters
        // (Note: TypeRegistry doesn't store annotations, so we can't check those)
        log.debug("  Returning FALSE - TypeRegistry event is runtime\n", .{});
        return false;
    }

    /// Does any proc implementing `event_path` carry the `[template]` annotation?
    /// Event-level comptime classification consults proc shape (the same way
    /// `findTransformProc` keys on proc annotations): a template proc renders
    /// per-invocation at the backend, so its flows are runtime-emitted.
    fn eventHasTemplateProc(self: *VisitorEmitter, event_path: *const ast.DottedPath) bool {
        for (self.all_items) |*item| {
            switch (item.*) {
                .proc_decl => |*pd| {
                    if (pd.path.segments.len != event_path.segments.len) continue;
                    var same = true;
                    for (pd.path.segments, event_path.segments) |a, b| {
                        if (!std.mem.eql(u8, a, b)) {
                            same = false;
                            break;
                        }
                    }
                    if (!same) continue;
                    for (pd.annotations) |ann| {
                        if (std.mem.eql(u8, ann, "template")) return true;
                    }
                },
                .module_decl => |*md| {
                    for (md.items) |*mod_item| {
                        if (mod_item.* != .proc_decl) continue;
                        const pd = &mod_item.proc_decl;
                        if (pd.path.segments.len != event_path.segments.len) continue;
                        var same = true;
                        for (pd.path.segments, event_path.segments) |a, b| {
                            if (!std.mem.eql(u8, a, b)) {
                                same = false;
                                break;
                            }
                        }
                        if (same) {
                            for (pd.annotations) |ann| {
                                if (std.mem.eql(u8, ann, "template")) return true;
                            }
                        }
                    }
                },
                else => {},
            }
        }
        return false;
    }

    fn findBranchField(
        self: *VisitorEmitter,
        event: *const ast.EventDecl,
        branch_name: []const u8,
        field_name: ?[]const u8,
    ) ?*const ast.Field {
        _ = self;
        for (event.branches) |branch| {
            if (!std.mem.eql(u8, branch.name, branch_name)) continue;
            if (field_name) |name| {
                for (branch.payload.fields) |*field| {
                    if (std.mem.eql(u8, field.name, name)) return field;
                }
            } else if (branch.payload.fields.len > 0) {
                return &branch.payload.fields[0];
            }
            return null;
        }
        return null;
    }

    // TODO: Implement visitor callbacks once context threading is solved
    // For now, we use manual iteration in visitItem()
};
