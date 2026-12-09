//! Canonical type identity: one module graph (path → ModuleId), one declared-
//! type scope ((ModuleId, name) → DeclKind), and one resolved type identity
//! (TypeId) every consumer shares. Spelling differences — `a/mod` vs `a.mod`,
//! `*mod:T` vs `mod:*T`, `Heap[i64]` vs `Heap_i64`, a phantom qualified against
//! a different import alias — collapse to ONE identity here instead of being
//! re-derived (and drifting) in each consumer.

const std = @import("std");
const ast = @import("ast");
const phantom_parser = @import("phantom_parser");
const struct_literal = @import("struct_literal");

pub const ModuleId = u32;
pub const MAIN_MODULE_ID: ModuleId = 0;
pub const UNKNOWN_MODULE_ID: ModuleId = std.math.maxInt(u32);

pub const ModuleEntry = struct {
    id: ModuleId,
    canonical_path: []const u8,
    logical_name: []const u8,
    imports: std.StringHashMap(ModuleId),
};

/// Both spellings of a module name: the dotted logical form and the slash
/// surface form. `names` are compared separator-blind by inserting both.
fn swapSeparators(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, name);
    for (out) |*c| {
        if (c.* == '.') c.* = '/' else if (c.* == '/') c.* = '.';
    }
    return out;
}

pub const ModuleGraph = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayListUnmanaged(ModuleEntry),
    by_canonical_path: std.StringHashMap(ModuleId),
    by_logical_name: std.StringHashMap(ModuleId),

    pub fn buildFromProgram(allocator: std.mem.Allocator, program: *const ast.Program) !ModuleGraph {
        const entry_path = if (program.entry_canonical_path.len > 0)
            program.entry_canonical_path
        else
            program.main_module_name;
        return buildFromItems(allocator, program.main_module_name, entry_path, program.items);
    }

    /// The item-level entry point: a caller holding items (not a Program)
    /// gets the same graph — top-level `items` are `MAIN_MODULE_ID`'s,
    /// `.module_decl` children register under their own canonical path.
    pub fn buildFromItems(allocator: std.mem.Allocator, main_name: []const u8, entry_path: []const u8, items: []const ast.Item) !ModuleGraph {
        var graph = ModuleGraph{
            .allocator = allocator,
            .entries = .{},
            .by_canonical_path = std.StringHashMap(ModuleId).init(allocator),
            .by_logical_name = std.StringHashMap(ModuleId).init(allocator),
        };
        errdefer graph.deinit();

        // The top level is always MAIN_MODULE_ID.
        _ = try graph.registerModule(entry_path, main_name);

        for (items) |*item| {
            if (item.* == .module_decl) {
                const md = &item.module_decl;
                _ = try graph.registerModule(md.canonical_path, md.logical_name);
            }
        }
        // Imports resolve after every module id exists — target ids come from
        // resolved_canonical_path stamps, with a logical-name fallback for
        // synthetic/unit-test ASTs that carry no stamps.
        try graph.registerImports(MAIN_MODULE_ID, items);
        for (items) |*item| {
            if (item.* != .module_decl) continue;
            const md = &item.module_decl;
            const mid = graph.by_canonical_path.get(md.canonical_path) orelse continue;
            try graph.registerImports(mid, md.items);
        }
        return graph;
    }

    fn registerModule(self: *ModuleGraph, canonical_path: []const u8, logical_name: []const u8) !ModuleId {
        if (self.by_canonical_path.get(canonical_path)) |existing| return existing;
        const id: ModuleId = @intCast(self.entries.items.len);
        try self.entries.append(self.allocator, .{
            .id = id,
            .canonical_path = try self.allocator.dupe(u8, canonical_path),
            .logical_name = try self.allocator.dupe(u8, logical_name),
            .imports = std.StringHashMap(ModuleId).init(self.allocator),
        });
        try self.by_canonical_path.put(try self.allocator.dupe(u8, canonical_path), id);
        if (logical_name.len > 0) {
            const dotted = try self.allocator.dupe(u8, logical_name);
            if (self.by_logical_name.get(dotted) == null) {
                try self.by_logical_name.put(dotted, id);
            } else {
                self.allocator.free(dotted);
            }
            const swapped = try swapSeparators(self.allocator, logical_name);
            if (!std.mem.eql(u8, swapped, logical_name)) {
                if (self.by_logical_name.get(swapped) == null) {
                    try self.by_logical_name.put(swapped, id);
                } else {
                    self.allocator.free(swapped);
                }
            } else {
                self.allocator.free(swapped);
            }
        }
        // A directory module and its index file are ONE identity (the
        // loader's moduleIdentity rule): index the sibling spelling too.
        if (std.mem.endsWith(u8, canonical_path, "/index.kz") or
            std.mem.endsWith(u8, canonical_path, "/index.k") or
            std.mem.endsWith(u8, canonical_path, "/index.kjs") or
            std.mem.endsWith(u8, canonical_path, "/index.kc") or
            std.mem.endsWith(u8, canonical_path, "/index.kgpu"))
        {
            const dir = std.fs.path.dirname(canonical_path) orelse canonical_path;
            const dir_key = try self.allocator.dupe(u8, dir);
            if (self.by_canonical_path.get(dir_key) == null) {
                try self.by_canonical_path.put(dir_key, id);
            } else {
                self.allocator.free(dir_key);
            }
        } else {
            // A plain canonical_path may BE a directory; index its index file
            // spelling when one exists on disk.
            const index_names = [_][]const u8{ "index.kz", "index.k", "index.kjs", "index.kc", "index.kgpu" };
            for (index_names) |index_name| {
                const idx = std.fs.path.join(self.allocator, &[_][]const u8{ canonical_path, index_name }) catch continue;
                defer self.allocator.free(idx);
                if (self.by_canonical_path.get(idx) != null) continue;
                std.fs.cwd().access(idx, .{}) catch continue;
                try self.by_canonical_path.put(try self.allocator.dupe(u8, idx), id);
            }
        }
        return id;
    }

    fn registerImports(self: *ModuleGraph, writing_mod: ModuleId, items: []const ast.Item) !void {
        const entry = &self.entries.items[writing_mod];
        for (items) |*item| {
            if (item.* != .import_decl) continue;
            const imp = &item.import_decl;
            var target: ?ModuleId = null;
            if (imp.resolved_canonical_path) |rp| {
                target = self.by_canonical_path.get(rp);
                // The stamp may name the index FILE of a directory module.
                if (target == null) {
                    if (std.fs.path.dirname(rp)) |dir| {
                        target = self.by_canonical_path.get(dir);
                    }
                }
            }
            if (target == null) {
                // Synthetic/unit-test ASTs carry no stamps — fall back to the
                // import spelling's own logical name.
                if (imp.local_name) |ln| {
                    target = self.moduleIdForLogicalName(ln);
                }
                if (target == null) target = self.moduleIdForLogicalName(imp.path);
            }
            const tid = target orelse continue;
            try putImport(self.allocator, entry, imp.path, tid);
            if (imp.local_name) |ln| {
                if (!std.mem.eql(u8, ln, imp.path)) {
                    try putImport(self.allocator, entry, ln, tid);
                }
            }
        }
    }

    fn putImport(allocator: std.mem.Allocator, entry: *ModuleEntry, spelling: []const u8, tid: ModuleId) !void {
        const key = try allocator.dupe(u8, spelling);
        if (entry.imports.get(key) == null) {
            try entry.imports.put(key, tid);
        } else {
            allocator.free(key);
        }
        const swapped = try swapSeparators(allocator, spelling);
        if (!std.mem.eql(u8, swapped, spelling)) {
            if (entry.imports.get(swapped) == null) {
                try entry.imports.put(swapped, tid);
            } else {
                allocator.free(swapped);
            }
        } else {
            allocator.free(swapped);
        }
    }

    pub fn deinit(self: *ModuleGraph) void {
        for (self.entries.items) |*e| {
            self.allocator.free(e.canonical_path);
            self.allocator.free(e.logical_name);
            var iit = e.imports.keyIterator();
            while (iit.next()) |k| self.allocator.free(k.*);
            e.imports.deinit();
        }
        self.entries.deinit(self.allocator);
        var pit = self.by_canonical_path.keyIterator();
        while (pit.next()) |k| self.allocator.free(k.*);
        self.by_canonical_path.deinit();
        var lit = self.by_logical_name.keyIterator();
        while (lit.next()) |k| self.allocator.free(k.*);
        self.by_logical_name.deinit();
    }

    /// A logical name in either separator convention — `app.alpha` and
    /// `app/alpha` name the same module.
    pub fn moduleIdForLogicalName(self: *const ModuleGraph, name: []const u8) ?ModuleId {
        if (self.by_logical_name.get(name)) |id| return id;
        var buf: [512]u8 = undefined;
        if (name.len > buf.len) return null;
        const swapped = buf[0..name.len];
        @memcpy(swapped, name);
        for (swapped) |*c| {
            if (c.* == '.') c.* = '/' else if (c.* == '/') c.* = '.';
        }
        return self.by_logical_name.get(swapped);
    }

    pub fn moduleIdForPath(self: *const ModuleGraph, canonical_path: []const u8) ?ModuleId {
        if (self.by_canonical_path.get(canonical_path)) |id| return id;
        // The directory/index equivalence holds both directions.
        if (std.fs.path.dirname(canonical_path)) |dir| {
            const base = std.fs.path.basename(canonical_path);
            if (std.mem.startsWith(u8, base, "index.")) {
                if (self.by_canonical_path.get(dir)) |id| return id;
            }
        }
        return null;
    }

    /// What module does `spelling` mean TO `writing_mod`? The writer's own
    /// imports first (alias spellings are per-importer), then the global
    /// logical-name table, then the writer's own logical name.
    pub fn resolveQualifier(self: *const ModuleGraph, writing_mod: ModuleId, spelling: []const u8) ?ModuleId {
        if (writing_mod != UNKNOWN_MODULE_ID and writing_mod < self.entries.items.len) {
            const entry = &self.entries.items[writing_mod];
            if (entry.imports.get(spelling)) |id| return id;
            var buf: [512]u8 = undefined;
            if (spelling.len <= buf.len) {
                const swapped = buf[0..spelling.len];
                @memcpy(swapped, spelling);
                for (swapped) |*c| {
                    if (c.* == '.') c.* = '/' else if (c.* == '/') c.* = '.';
                }
                if (entry.imports.get(swapped)) |id| return id;
            }
            if (self.moduleIdForLogicalName(spelling)) |id| return id;
            const own = entry.logical_name;
            if (namesMatch(own, spelling)) return writing_mod;
            return null;
        }
        return self.moduleIdForLogicalName(spelling);
    }

    fn namesMatch(a: []const u8, b: []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |ca, cb| {
            const na = if (ca == '/') '.' else ca;
            const nb = if (cb == '/') '.' else cb;
            if (na != nb) return false;
        }
        return true;
    }

    /// Diagnostic spelling: slash canon for modules (`app/alpha`), the
    /// main module's logical name for MAIN, `?` for UNKNOWN.
    pub fn displayName(self: *const ModuleGraph, allocator: std.mem.Allocator, id: ModuleId) ![]u8 {
        if (id == UNKNOWN_MODULE_ID) return allocator.dupe(u8, "?");
        if (id >= self.entries.items.len) return allocator.dupe(u8, "?");
        const name = self.entries.items[id].logical_name;
        const out = try allocator.dupe(u8, if (name.len > 0) name else "input");
        for (out) |*c| {
            if (c.* == '.') c.* = '/';
        }
        return out;
    }
};

pub const DeclKind = enum { host, proto, terminal, foreign, node, nominal_legacy };

const DeclKey = struct { module: ModuleId, name: []const u8 };

const DeclKeyContext = struct {
    pub fn hash(_: DeclKeyContext, k: DeclKey) u32 {
        var h = std.hash.Wyhash.init(0);
        h.update(std.mem.asBytes(&k.module));
        h.update(k.name);
        return @truncate(h.final());
    }
    pub fn eql(_: DeclKeyContext, a: DeclKey, b: DeclKey) bool {
        return a.module == b.module and std.mem.eql(u8, a.name, b.name);
    }
};

const ReExport = struct { alias_module: ModuleId, target_module: ModuleId, target_name: []const u8 };

pub const TypeScope = struct {
    allocator: std.mem.Allocator,
    decls: std.HashMap(DeclKey, DeclKind, DeclKeyContext, std.hash_map.default_max_load_percentage),
    names_anywhere: std.StringHashMap(void),
    // (alias_module, alias_name) → (target_module, target_name)
    reexports: std.HashMap(DeclKey, ReExport, DeclKeyContext, std.hash_map.default_max_load_percentage),

    pub fn buildFromPrograms(
        allocator: std.mem.Allocator,
        source_ast: *const ast.Program,
        declared_types_ast: ?*const ast.Program,
        graph: *const ModuleGraph,
    ) !TypeScope {
        var scope = TypeScope{
            .allocator = allocator,
            .decls = std.HashMap(DeclKey, DeclKind, DeclKeyContext, std.hash_map.default_max_load_percentage).init(allocator),
            .names_anywhere = std.StringHashMap(void).init(allocator),
            .reexports = std.HashMap(DeclKey, ReExport, DeclKeyContext, std.hash_map.default_max_load_percentage).init(allocator),
        };
        errdefer scope.deinit();

        // Host decls live in BOTH representations (host_line blobs and
        // host_type_decl items), in the source program AND the declared-types
        // twin when one is carried.
        try scope.collectHostDecls(source_ast, MAIN_MODULE_ID, graph);
        if (declared_types_ast) |dt| {
            try scope.collectHostDecls(dt, MAIN_MODULE_ID, graph);
        }
        // Koru-side declared types come from the declaration AST when the
        // caller keeps the pre-transform twin; otherwise the source itself.
        const decl_source = declared_types_ast orelse source_ast;
        try scope.collectKoruDecls(decl_source, MAIN_MODULE_ID, graph);
        return scope;
    }

    fn collectHostDecls(self: *TypeScope, program: *const ast.Program, mod: ModuleId, graph: *const ModuleGraph) !void {
        try self.scanHostItems(program.items, mod, graph);
    }

    fn scanHostItems(self: *TypeScope, items: []const ast.Item, mod: ModuleId, graph: *const ModuleGraph) !void {
        for (items) |item| {
            switch (item) {
                .host_line => |hl| try self.scanHostLine(hl.content, mod, graph),
                .host_type_decl => |ht| try self.registerDecl(mod, ht.name, .host),
                .module_decl => |md| {
                    const sub = graph.moduleIdForPath(md.canonical_path) orelse mod;
                    try self.scanHostItems(md.items, sub, graph);
                },
                else => {},
            }
        }
    }

    fn scanHostLine(self: *TypeScope, content: []const u8, mod: ModuleId, graph: *const ModuleGraph) !void {
        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == ' ' or line[0] == '\t') continue;
            var rest = line;
            if (std.mem.startsWith(u8, rest, "pub ")) rest = rest[4..];
            if (!std.mem.startsWith(u8, rest, "const ")) continue;
            rest = rest[6..];
            var end: usize = 0;
            while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) end += 1;
            if (end == 0) continue;
            const name = rest[0..end];
            try self.registerDecl(mod, name, .host);
            try self.scanReExport(name, rest[end..], mod, graph);
        }
    }

    /// Parse `@import("root").koru_<m1>[.koru_<m2>...].<TypeName>` into
    /// `(target_module_id, target_name)`. Emitted Zig container chains use
    /// `@import("root").koru_std.koru_interpreter.Value` both in host
    /// re-exports (`koru_std/runtime.kz`) and inline field signatures
    /// (`koru_std/cell.run.kz`).
    fn resolveRootContainerRef(
        allocator: std.mem.Allocator,
        s: []const u8,
        graph: *const ModuleGraph,
    ) !?struct { module: ModuleId, name: []const u8 } {
        const prefix = "@import(\"root\").";
        if (!std.mem.startsWith(u8, s, prefix)) return null;
        const tail = std.mem.trim(u8, s[prefix.len..], " \t\r");
        var segs = std.ArrayListUnmanaged([]const u8){};
        defer segs.deinit(allocator);
        var it = std.mem.tokenizeScalar(u8, tail, '.');
        while (it.next()) |seg_raw| {
            var seg = std.mem.trim(u8, seg_raw, " \t\r");
            if (std.mem.startsWith(u8, seg, "koru_")) seg = seg[5..];
            if (seg.len == 0) return null;
            try segs.append(allocator, seg);
        }
        if (segs.items.len < 2) return null;
        const tn = segs.items[segs.items.len - 1];
        if (!isIdent(tn)) return null;
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(allocator);
        for (segs.items[0 .. segs.items.len - 1], 0..) |seg, i| {
            if (i > 0) try buf.append(allocator, '/');
            try buf.appendSlice(allocator, seg);
        }
        const tm = graph.moduleIdForLogicalName(buf.items) orelse return null;
        return .{ .module = tm, .name = tn };
    }

    /// A host re-export: `const Alias = <mod_ref>.<Target>;` — possibly
    /// through a container chain (`koru_a.koru_b.Target`) or `@import`.
    /// `koru_` is the emitted-code prefix, not part of the logical name.
    fn scanReExport(self: *TypeScope, alias_name: []const u8, tail: []const u8, mod: ModuleId, graph: *const ModuleGraph) !void {
        var rest = std.mem.trim(u8, tail, " \t\r");
        if (!std.mem.startsWith(u8, rest, "=")) return;
        rest = std.mem.trim(u8, rest[1..], " \t\r");
        if (std.mem.endsWith(u8, rest, ";")) rest = std.mem.trim(u8, rest[0 .. rest.len - 1], " \t\r");
        if (rest.len == 0) return;

        var target_name: []const u8 = undefined;
        var mod_spelling: []const u8 = undefined;
        if (std.mem.startsWith(u8, rest, "@import")) {
            if (try resolveRootContainerRef(self.allocator, rest, graph)) |ref| {
                try self.putReExport(mod, alias_name, ref.module, ref.name);
                return;
            }
            // `@import("path").Target` — resolve the path string directly.
            const q0 = std.mem.indexOfScalar(u8, rest, '"') orelse return;
            const q1 = std.mem.indexOfScalarPos(u8, rest, q0 + 1, '"') orelse return;
            const path = rest[q0 + 1 .. q1];
            const after = std.mem.trim(u8, rest[q1 + 1 ..], " \t\r");
            if (after.len < 2 or after[0] != ')') {}
            const dot = std.mem.indexOfScalar(u8, after, '.') orelse return;
            const tn = std.mem.trim(u8, after[dot + 1 ..], " \t\r");
            if (!isIdent(tn)) return;
            target_name = tn;
            if (graph.moduleIdForPath(path)) |tm| {
                try self.putReExport(mod, alias_name, tm, target_name);
            } else {
                // The path may be a logical spelling.
                if (graph.moduleIdForLogicalName(path)) |tm| {
                    try self.putReExport(mod, alias_name, tm, target_name);
                }
            }
            return;
        }
        // Dotted container chain: split on '.', drop `koru_` prefixes, the
        // LAST segment is the target name and the rest is the module chain.
        var segs = std.ArrayListUnmanaged([]const u8){};
        defer segs.deinit(self.allocator);
        var it = std.mem.tokenizeScalar(u8, rest, '.');
        while (it.next()) |seg_raw| {
            var seg = std.mem.trim(u8, seg_raw, " \t\r");
            if (std.mem.startsWith(u8, seg, "koru_")) seg = seg[5..];
            if (seg.len == 0) return;
            try segs.append(self.allocator, seg);
        }
        if (segs.items.len < 2) return;
        const tn = segs.items[segs.items.len - 1];
        if (!isIdent(tn)) return;
        target_name = tn;
        // Rejoin the module chain with '/' so resolveQualifier sees the
        // canonical spelling form.
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(self.allocator);
        for (segs.items[0 .. segs.items.len - 1], 0..) |seg, i| {
            if (i > 0) try buf.append(self.allocator, '/');
            try buf.appendSlice(self.allocator, seg);
        }
        mod_spelling = buf.items;
        const tm = graph.resolveQualifier(mod, mod_spelling) orelse
            graph.moduleIdForLogicalName(mod_spelling) orelse return;
        try self.putReExport(mod, alias_name, tm, target_name);
    }

    fn putReExport(self: *TypeScope, alias_mod: ModuleId, alias_name: []const u8, target_mod: ModuleId, target_name: []const u8) !void {
        const key = DeclKey{ .module = alias_mod, .name = try self.allocator.dupe(u8, alias_name) };
        const val = ReExport{
            .alias_module = alias_mod,
            .target_module = target_mod,
            .target_name = try self.allocator.dupe(u8, target_name),
        };
        try self.reexports.put(key, val);
    }

    fn collectKoruDecls(self: *TypeScope, program: *const ast.Program, mod: ModuleId, graph: *const ModuleGraph) !void {
        try self.scanKoruItems(program.items, mod, graph);
    }

    fn scanKoruItems(self: *TypeScope, items: []const ast.Item, mod: ModuleId, graph: *const ModuleGraph) !void {
        for (items) |item| {
            switch (item) {
                .module_decl => |md| {
                    const sub = graph.moduleIdForPath(md.canonical_path) orelse mod;
                    try self.scanKoruItems(md.items, sub, graph);
                },
                .flow => |flow| {
                    const inv = flow.inv();
                    const mq = inv.path.module_qualifier orelse continue;
                    const is_types = namesMatchSep(mq, "std.types");
                    const is_proto = namesMatchSep(mq, "std.proto");
                    const is_foreign = namesMatchSep(mq, "std.foreign");
                    const is_tree = namesMatchSep(mq, "std.tree");
                    if (!(is_types or is_proto or is_foreign or is_tree)) continue;
                    if (inv.path.segments.len == 0 or inv.args.len == 0) continue;
                    const verb = inv.path.segments[inv.path.segments.len - 1];
                    var kind: ?DeclKind = null;
                    if (is_types and std.mem.eql(u8, verb, "proto")) {
                        kind = .proto;
                    } else if (is_types and std.mem.eql(u8, verb, "struct")) {
                        kind = .nominal_legacy;
                    } else if (is_types) {
                        kind = .nominal_legacy; // other std/types declaration tors
                    } else if (is_proto and std.mem.eql(u8, verb, "default")) {
                        kind = .proto;
                    } else if (is_proto and isScalarVerb(verb)) {
                        kind = .terminal;
                    } else if (is_foreign and std.mem.eql(u8, verb, "struct")) {
                        kind = .foreign;
                    } else if (is_tree and std.mem.eql(u8, verb, "node")) {
                        kind = .node;
                    }
                    const k = kind orelse continue;
                    var name = inv.args[0].value;
                    if (inv.args[0].had_explicit_label) {
                        const label = std.mem.trim(u8, inv.args[0].name, " \t");
                        name = if (std.mem.endsWith(u8, label, "<"))
                            std.mem.trim(u8, label[0 .. label.len - 1], " \t")
                        else
                            label;
                    }
                    if (name.len >= 2 and name[0] == '"' and name[name.len - 1] == '"')
                        name = name[1 .. name.len - 1];
                    if (name.len == 0) continue;
                    try self.registerDecl(mod, name, k);
                    if (k == .proto) {
                        // The derived container is a second declared identity.
                        const container = try std.fmt.allocPrint(self.allocator, "List_{s}", .{name});
                        defer self.allocator.free(container);
                        try self.registerDecl(mod, container, .proto);
                    }
                },
                else => {},
            }
        }
    }

    fn registerDecl(self: *TypeScope, mod: ModuleId, name: []const u8, kind: DeclKind) !void {
        const key = DeclKey{ .module = mod, .name = name };
        if (!self.decls.contains(key)) {
            const owned = try self.allocator.dupe(u8, name);
            try self.decls.put(.{ .module = mod, .name = owned }, kind);
        }
        if (!self.names_anywhere.contains(name)) {
            try self.names_anywhere.put(try self.allocator.dupe(u8, name), {});
        }
    }

    pub fn deinit(self: *TypeScope) void {
        var dit = self.decls.keyIterator();
        while (dit.next()) |k| self.allocator.free(k.name);
        self.decls.deinit();
        var nit = self.names_anywhere.keyIterator();
        while (nit.next()) |k| self.allocator.free(k.*);
        self.names_anywhere.deinit();
        var rit = self.reexports.iterator();
        while (rit.next()) |e| {
            self.allocator.free(e.key_ptr.name);
            self.allocator.free(e.value_ptr.target_name);
        }
        self.reexports.deinit();
    }

    pub const CanonicalNominal = struct { module: ModuleId, name: []const u8 };

    /// Follow host re-export chains: `(mid, Token)` → `(origin, Token)` when
    /// `mid` declares `const Token = origin.Token`. Cycle-guarded (depth 16).
    pub fn canonicalizeNominal(self: *const TypeScope, mod: ModuleId, name: []const u8) CanonicalNominal {
        var cur_mod = mod;
        var cur_name = name;
        var depth: usize = 0;
        while (depth < 16) : (depth += 1) {
            const re = self.reexports.get(.{ .module = cur_mod, .name = cur_name }) orelse break;
            cur_mod = re.target_module;
            cur_name = re.target_name;
        }
        return .{ .module = cur_mod, .name = cur_name };
    }

    /// The single ModuleId declaring `name`, or null when zero or 2+ modules
    /// declare it (a bare spelling can't pick between two homes).
    pub fn uniqueDeclaringModule(self: *const TypeScope, name: []const u8) ?ModuleId {
        var found: ?ModuleId = null;
        var it = self.decls.keyIterator();
        while (it.next()) |k| {
            if (!std.mem.eql(u8, k.name, name)) continue;
            if (found) |f| {
                if (f != k.module) return null; // declared in 2+ homes
            } else found = k.module;
        }
        return found;
    }

    pub fn isDeclaredIn(self: *const TypeScope, mod: ModuleId, name: []const u8) bool {
        return self.decls.contains(.{ .module = mod, .name = name });
    }

    pub fn isDeclaredAnywhere(self: *const TypeScope, name: []const u8) bool {
        return self.names_anywhere.contains(name);
    }

    pub fn isTerminal(self: *const TypeScope, mod: ModuleId, name: []const u8) bool {
        const k = self.decls.get(.{ .module = mod, .name = name }) orelse return false;
        return k == .terminal;
    }

    /// A Koru-minted identity (proto/terminal/foreign/node/nominal), NOT a
    /// host decl — the literal-to-nominal-terminal distinction consumers
    /// need to preserve.
    pub fn isDeclaredNonHost(self: *const TypeScope, mod: ModuleId, name: []const u8) bool {
        const k = self.decls.get(.{ .module = mod, .name = name }) orelse return false;
        return k != .host;
    }
};

fn isIdent(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn namesMatchSep(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const na = if (ca == '/') '.' else ca;
        const nb = if (cb == '/') '.' else cb;
        if (na != nb) return false;
    }
    return true;
}

fn isScalarVerb(verb: []const u8) bool {
    const scalars = [_][]const u8{
        "i8", "i16", "i32", "i64", "i128",
        "u8", "u16", "u32", "u64", "u128",
        "f16", "f32", "f64", "f80", "f128",
        "bool", "string", "isize", "usize",
    };
    for (scalars) |s| {
        if (std.mem.eql(u8, verb, s)) return true;
    }
    return false;
}

/// Zig scalars + Koru's `string` — types that exist without a module and can
/// never be shadowed except by an explicit scope declaration of that name.
pub fn isZigPrimitive(name: []const u8) bool {
    const fixed = [_][]const u8{
        "isize",          "usize",        "bool",       "string",
        "void",           "anyopaque",    "anyerror",   "type",
        "comptime_int",   "comptime_float", "noreturn",
    };
    for (fixed) |f| {
        if (std.mem.eql(u8, name, f)) return true;
    }
    if (std.mem.startsWith(u8, name, "c_")) return true;
    // iN / uN / fN scalar spellings.
    if (name.len >= 2 and (name[0] == 'i' or name[0] == 'u' or name[0] == 'f')) {
        var all_digits = true;
        for (name[1..]) |c| {
            if (!std.ascii.isDigit(c)) {
                all_digits = false;
                break;
            }
        }
        if (all_digits) return true;
    }
    return false;
}

/// Compiler/ABI intrinsic type names. Unlike Zig primitives, a module CAN
/// declare these (`pub const File = struct` in fs.kz) — they are only
/// primitive when bare and undeclared.
pub fn isCompilerIntrinsic(name: []const u8) bool {
    const fixed = [_][]const u8{
        "Source",         "File",         "EmbedFile",  "Expression",
        "InvocationMeta", "Program",      "SiteResult", "ExplainReport",
        "Item",           "Invocation",   "EventDecl",  "ProcDecl",
        "Flow",           "Branch",       "Continuation", "ASTNode",
    };
    for (fixed) |f| {
        if (std.mem.eql(u8, name, f)) return true;
    }
    return false;
}

/// Kept for Phase-1 callers; prefers the split predicates.
pub fn isPrimitiveOrIntrinsic(name: []const u8) bool {
    return isZigPrimitive(name) or isCompilerIntrinsic(name);
}

pub const BaseId = union(enum) {
    primitive: []const u8,
    nominal: struct { module: ModuleId, name: []const u8 },
    unresolved_nominal: struct { module_spelling: []const u8, name: []const u8 },
    record: []const u8,
};

pub const Modifiers = struct {
    is_optional: bool,
    /// Normalized modifier stack AFTER the leading `?`: "", "*", "*const",
    /// "[]", "[]const", "[8]", "**", ...
    inner_mods: []const u8,
};

pub const QualId = struct {
    state_module: ModuleId,
    unresolved_module: ?[]const u8 = null,
    state_name: []const u8,
    classes: []const []const u8 = &.{},

    pub fn deinit(self: *const QualId, allocator: std.mem.Allocator) void {
        if (self.unresolved_module) |u| allocator.free(u);
        allocator.free(self.state_name);
        for (self.classes) |c| allocator.free(c);
        if (self.classes.len > 0) allocator.free(self.classes);
    }
};

pub const TypeId = struct {
    base: BaseId,
    mods: Modifiers,
    qual: ?QualId = null,

    /// Free every allocation resolveType made. Only meaningful when
    /// resolveType ran on a non-arena allocator.
    pub fn deinit(self: *const TypeId, allocator: std.mem.Allocator) void {
        switch (self.base) {
            .primitive => |p| allocator.free(p),
            .nominal => |n| allocator.free(n.name),
            .unresolved_nominal => |u| {
                allocator.free(u.module_spelling);
                allocator.free(u.name);
            },
            .record => |r| allocator.free(r),
        }
        if (self.mods.inner_mods.len > 0) allocator.free(self.mods.inner_mods);
        if (self.qual) |*q| q.deinit(allocator);
    }

    /// Deep copy — every slice a fresh dupe on `allocator`, so the clone's
    /// deinit frees its own memory.
    pub fn clone(self: TypeId, allocator: std.mem.Allocator) !TypeId {
        var out = TypeId{
            .base = switch (self.base) {
                .primitive => |p| .{ .primitive = try allocator.dupe(u8, p) },
                .nominal => |n| .{ .nominal = .{ .module = n.module, .name = try allocator.dupe(u8, n.name) } },
                .unresolved_nominal => |u| .{ .unresolved_nominal = .{
                    .module_spelling = try allocator.dupe(u8, u.module_spelling),
                    .name = try allocator.dupe(u8, u.name),
                } },
                .record => |r| .{ .record = try allocator.dupe(u8, r) },
            },
            .mods = .{
                .is_optional = self.mods.is_optional,
                .inner_mods = if (self.mods.inner_mods.len > 0) try allocator.dupe(u8, self.mods.inner_mods) else "",
            },
        };
        if (self.qual) |q| {
            out.qual = QualId{
                .state_module = q.state_module,
                .unresolved_module = if (q.unresolved_module) |u| try allocator.dupe(u8, u) else null,
                .state_name = try allocator.dupe(u8, q.state_name),
                .classes = blk: {
                    if (q.classes.len == 0) break :blk &.{};
                    const cs = try allocator.alloc([]const u8, q.classes.len);
                    for (q.classes, 0..) |c, i| cs[i] = try allocator.dupe(u8, c);
                    break :blk cs;
                },
            };
        }
        return out;
    }
};

/// Numeric Zig scalars — the widening-allowed set (`i32` into `i64` is fine;
/// `string`/`bool`/`void` never are).
pub fn isNumericPrimitive(name: []const u8) bool {
    const fixed = [_][]const u8{
        "isize",      "usize",      "comptime_int", "comptime_float",
        "c_int",      "c_uint",     "c_long",       "c_ulong",
        "c_short",    "c_ushort",   "c_longlong",   "c_ulonglong",
        "c_longdouble",
    };
    for (fixed) |f| {
        if (std.mem.eql(u8, name, f)) return true;
    }
    if (name.len >= 2 and (name[0] == 'i' or name[0] == 'u' or name[0] == 'f')) {
        var all_digits = true;
        for (name[1..]) |c| {
            if (!std.ascii.isDigit(c)) {
                all_digits = false;
                break;
            }
        }
        if (all_digits) return true;
    }
    return false;
}

const TypePrefixes = [_][]const u8{
    "?[:0]const ", "?[]const ", "[:0]const ", "[]const ",
    "?*const ",    "*const ",   "?[:0]",      "[:0]",
    "?[]",         "[]",        "?*",         "?",
    "*",
};

/// Consume stacked leading Zig type modifiers (`?`, `*`, `*const `, `[]`,
/// `[]const `, `[:0]`, `[:0]const `, `[N]`, `[N:0]`, `[_]`) and return the
/// prefix length. Stops before any identifier or `@import`.
fn leadingModifierLen(s: []const u8) usize {
    var pos: usize = 0;
    while (pos < s.len) {
        const rest = s[pos..];
        var matched = false;
        for (TypePrefixes) |p| {
            if (std.mem.startsWith(u8, rest, p)) {
                pos += p.len;
                matched = true;
                break;
            }
        }
        if (matched) continue;
        // Fixed-size array or sentinel slice/array prefix: `[N]`, `[N:0]`, `[_]`
        // optionally followed by `const `.
        if (rest[0] == '[') {
            if (std.mem.indexOfScalar(u8, rest, ']')) |close| {
                pos += close + 1;
                if (std.mem.startsWith(u8, s[pos..], "const ")) pos += 6;
                continue;
            }
        }
        break;
    }
    return pos;
}

/// Split a modifier prefix string into (optional?, inner spelling).
/// `?*const ` → (true, "*const"), `*const ` → (false, "*const"), "" → (false, "").
fn splitMods(mods: []const u8) Modifiers {
    var m = std.mem.trim(u8, mods, " \t");
    var optional = false;
    if (m.len > 0 and m[0] == '?') {
        optional = true;
        m = std.mem.trimLeft(u8, m[1..], " \t");
    }
    return .{ .is_optional = optional, .inner_mods = m };
}

/// `Ident[p1,p2]` → `Ident_p1_p2` — the synthesized-decl spelling. Only when
/// the bracket content is a type-param list (struct_literal's discriminator).
fn canonicalizeBrackets(allocator: std.mem.Allocator, s: []const u8) !?[]u8 {
    var out = std.ArrayList(u8).empty;
    var changed = false;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        const is_ident_start = std.ascii.isAlphabetic(c) or c == '_';
        if (!is_ident_start) {
            try out.append(allocator, c);
            i += 1;
            continue;
        }
        var j = i + 1;
        while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '_' or s[j] == '-')) : (j += 1) {}
        const name = s[i..j];
        if (j < s.len and s[j] == '[') {
            var depth: i32 = 1;
            var k = j + 1;
            while (k < s.len and depth > 0) : (k += 1) {
                if (s[k] == '[') depth += 1;
                if (s[k] == ']') depth -= 1;
            }
            if (depth == 0) {
                const content = s[j + 1 .. k - 1];
                if (struct_literal.bracketContentIsTypeParams(content)) {
                    var params = std.ArrayList([]const u8).empty;
                    var pstart: usize = 0;
                    var pd: i32 = 0;
                    var pi: usize = 0;
                    while (pi <= content.len) : (pi += 1) {
                        const atend = pi == content.len;
                        const pc: u8 = if (atend) ',' else content[pi];
                        if (!atend) {
                            switch (pc) {
                                '[', '{', '(', '<' => pd += 1,
                                ']', '}', ')', '>' => pd -= 1,
                                else => {},
                            }
                        }
                        if (pc == ',' and pd == 0) {
                            const el = std.mem.trim(u8, content[pstart..pi], " \t\r\n");
                            if (el.len > 0) {
                                const rw = try canonicalizeBrackets(allocator, el);
                                try params.append(allocator, rw orelse el);
                            }
                            pstart = pi + 1;
                        }
                    }
                    try out.appendSlice(allocator, name);
                    for (params.items) |p| {
                        try out.append(allocator, '_');
                        try out.appendSlice(allocator, p);
                    }
                    i = k;
                    changed = true;
                    continue;
                }
            }
        }
        try out.appendSlice(allocator, name);
        i = j;
    }
    if (!changed) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

/// Find the LAST top-level `:` in a type string — the module qualifier
/// separator. Record field labels (`{ x: T }`) are skipped by the
/// whitespace-after rule, and colons inside `[...]` / `(...)` / `{...}`
/// (such as sentinel slices `[:0]u8` or `[N:0]u8`) are ignored.
fn lastQualifierColon(s: []const u8) ?usize {
    var found: ?usize = null;
    var depth: i32 = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        switch (s[i]) {
            '[', '(', '{' => depth += 1,
            ']', ')', '}' => if (depth > 0) {
                depth -= 1;
            },
            ':' => if (depth == 0 and i + 1 < s.len and !std.ascii.isWhitespace(s[i + 1])) {
                found = i;
            },
            else => {},
        }
    }
    return found;
}

/// Resolve a raw type string (+optional phantom) in the context of the module
/// that wrote it. Modifier prefixes on EITHER side of `mod:` collapse; a
/// legacy double-stamp (`input:*app/db:Handle`) takes the rightmost qualifier.
pub fn resolveType(
    allocator: std.mem.Allocator,
    raw_type: []const u8,
    field_module_path: ?[]const u8,
    raw_phantom: ?[]const u8,
    writing_mod: ModuleId,
    graph: *const ModuleGraph,
    scope: ?*const TypeScope,
) !TypeId {
    var work = std.mem.trim(u8, raw_type, " \t");

    // Inline phantom tail: `*mod:T<state>` — when raw_phantom is null and the
    // type ends with `>`, split the `<...>` off and treat it as the phantom.
    var phantom_str = raw_phantom;
    if (phantom_str == null and work.len > 0 and work[work.len - 1] == '>') {
        var depth: i32 = 0;
        var lt: ?usize = null;
        var idx = work.len;
        while (idx > 0) {
            idx -= 1;
            if (work[idx] == '>') depth += 1;
            if (work[idx] == '<') {
                depth -= 1;
                if (depth == 0) {
                    lt = idx;
                    break;
                }
            }
        }
        if (lt) |l| {
            phantom_str = work[l + 1 .. work.len - 1];
            work = std.mem.trim(u8, work[0..l], " \t");
        }
    }

    // Record types: `{ a: T, b: U }` stay verbatim — a base with inner
    // structure, not a nominal.
    if (work.len >= 2 and work[0] == '{' and work[work.len - 1] == '}') {
        var tid = TypeId{
            .base = .{ .record = try allocator.dupe(u8, work) },
            .mods = .{ .is_optional = false, .inner_mods = "" },
        };
        tid.qual = try resolvePhantom(allocator, phantom_str, tid.base, writing_mod, graph);
        return tid;
    }

    // Split the RIGHTMOST qualifier colon: `input:*app/db:Handle` →
    // mod spelling `input:*app/db`... no — the rightmost `:` splits at
    // `db:Handle` leaving `input:*app/db` as prefix; the inner `:` belongs
    // to the module path. Strip modifiers from BOTH sides after the split.
    var mod_spelling: ?[]const u8 = field_module_path;
    var name_part = work;
    var prefix_mods: []const u8 = "";
    if (lastQualifierColon(work)) |ci| {
        // Walk back over path chars to find the spelling start.
        var start = ci;
        while (start > 0) {
            const c = work[start - 1];
            const is_path_char = std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '/' or c == '.';
            if (!is_path_char) break;
            start -= 1;
        }
        // Modifiers may sit BETWEEN the spelling start and an earlier colon
        // (`input:*app/db:Handle` — the `*` before `app` belongs to mods,
        // `input:` is a stale stamp). Take the RIGHTMOST qualifier.
        mod_spelling = work[start..ci];
        name_part = work[ci + 1 ..];
        prefix_mods = work[0..start];
        // A stale qualifier may hide in prefix_mods (`input:*` before the
        // real path) — drop everything up to and including its colon.
        if (std.mem.lastIndexOfScalar(u8, prefix_mods, ':')) |pc| {
            prefix_mods = prefix_mods[pc + 1 ..];
        }
    }
    // Strip leading modifiers from prefix AND from the name side
    // (`app/db:*Handle`, `app/db:?*const Handle`, `[:0]u8`, `*const [3]i32`).
    var inner = std.mem.trim(u8, name_part, " \t");
    const inner_prefix_len = leadingModifierLen(inner);
    const name_mods = inner[0..inner_prefix_len];
    inner = inner[inner_prefix_len..];
    const combined_mods = try std.fmt.allocPrint(allocator, "{s}{s}", .{
        std.mem.trim(u8, prefix_mods, " \t"), name_mods,
    });
    var mods = splitMods(combined_mods);

    // Bracket canonicalization on the bare name: `Heap[i64]` → `Heap_i64`.
    var name = inner;
    var bracket_rw: ?[]u8 = null;
    defer if (bracket_rw) |rw| allocator.free(rw);
    if (try canonicalizeBrackets(allocator, name)) |rw| {
        name = rw;
        bracket_rw = rw;
    }

    const toNominal = struct {
        fn f(alloc: std.mem.Allocator, module: ModuleId, type_name: []const u8, sc: ?*const TypeScope) !BaseId {
            const canon = if (sc) |s| s.canonicalizeNominal(module, type_name) else TypeScope.CanonicalNominal{ .module = module, .name = type_name };
            return .{ .nominal = .{ .module = canon.module, .name = try alloc.dupe(u8, canon.name) } };
        }
    }.f;

    var base: BaseId = undefined;
    if (try TypeScope.resolveRootContainerRef(allocator, name, graph)) |ref| {
        // Inline emitted-container reference: `@import("root").koru_std.koru_interpreter.Value`
        base = try toNominal(allocator, ref.module, ref.name, scope);
    } else if (isZigPrimitive(name)) {
        // An explicit qualifier naming a module that DECLARES a type of this
        // name wins over the primitive read; otherwise Zig primitives are
        // never module-stamped.
        var shadowed = false;
        if (mod_spelling) |ms| {
            if (scope != null) {
                if (graph.resolveQualifier(writing_mod, ms)) |tm| {
                    if (scope.?.isDeclaredIn(tm, name)) {
                        base = try toNominal(allocator, tm, name, scope);
                        shadowed = true;
                    }
                }
            }
        }
        if (!shadowed) {
            base = .{ .primitive = try allocator.dupe(u8, name) };
        }
    } else if (isCompilerIntrinsic(name)) {
        // Intrinsics (`File`, `Program`, `Item`, ...) are primitive only when BARE
        // and undeclared. An explicit qualifier (`*a/fs:File`), a declaration in the
        // writing module (`pub const File = struct` in fs.kz), or a phantom-qualified
        // home declaring it (`*Item` with `app.lib:live`) makes them module-owned nominals.
        if (mod_spelling) |ms| {
            if (graph.resolveQualifier(writing_mod, ms)) |tm| {
                base = try toNominal(allocator, tm, name, scope);
            } else {
                base = .{ .unresolved_nominal = .{
                    .module_spelling = try allocator.dupe(u8, ms),
                    .name = try allocator.dupe(u8, name),
                } };
            }
        } else if (scope != null and scope.?.isDeclaredIn(writing_mod, name)) {
            base = try toNominal(allocator, writing_mod, name, scope);
        } else blk: {
            if (scope != null) {
                if (phantom_str) |ph| {
                    if (std.mem.lastIndexOfScalar(u8, ph, ':')) |pc| {
                        var ph_mod_spelling = std.mem.trim(u8, ph[0..pc], " \t");
                        if (ph_mod_spelling.len > 0 and ph_mod_spelling[0] == '!') ph_mod_spelling = ph_mod_spelling[1..];
                        if (graph.resolveQualifier(writing_mod, ph_mod_spelling)) |mph| {
                            if (scope.?.isDeclaredIn(mph, name)) {
                                base = try toNominal(allocator, mph, name, scope);
                                break :blk;
                            }
                        }
                    }
                }
            }
            base = .{ .primitive = try allocator.dupe(u8, name) };
        }
    } else if (mod_spelling) |ms| {
        if (graph.resolveQualifier(writing_mod, ms)) |tm| {
            base = try toNominal(allocator, tm, name, scope);
        } else {
            base = .{ .unresolved_nominal = .{
                .module_spelling = try allocator.dupe(u8, ms),
                .name = try allocator.dupe(u8, name),
            } };
        }
    } else {
        // Bare nominal: the writing module keeps a name it declares itself
        // (`alpha:mint -> *Handle` stays M_alpha). An undeclared-in-writer
        // name adopts the phantom's own qualifier when that home declares it
        // (a Stage-C synthesized `*Pending<app/lib/pend:open!>` inside input),
        // else its unique declaring module — never collapses to a guess when
        // two modules mint the name.
        var home = writing_mod;
        if (scope != null and !scope.?.isDeclaredIn(writing_mod, name)) {
            var resolved = false;
            if (phantom_str) |ph| {
                if (std.mem.lastIndexOfScalar(u8, ph, ':')) |pc| {
                    const ph_mod_spelling = ph[0..pc];
                    if (graph.resolveQualifier(writing_mod, ph_mod_spelling)) |mph| {
                        if (scope.?.isDeclaredIn(mph, name)) {
                            home = mph;
                            resolved = true;
                        }
                    }
                }
            }
            if (!resolved) {
                if (scope.?.uniqueDeclaringModule(name)) |m_only| home = m_only;
            }
        }
        base = try toNominal(allocator, home, name, scope);
    }
    // combined_mods was built on allocator; splitMods slices it — keep it
    // alive by duping the inner stack onto the caller's allocator.
    const inner_owned = try allocator.dupe(u8, mods.inner_mods);
    allocator.free(combined_mods);
    mods.inner_mods = inner_owned;
    var tid = TypeId{ .base = base, .mods = mods };
    // `[]const u8` IS `string` (`const string = []const u8`) — collapse to
    // the canonical name so the two spellings are one identity.
    if (tid.base == .primitive and std.mem.eql(u8, tid.base.primitive, "u8") and
        std.mem.eql(u8, tid.mods.inner_mods, "[]const"))
    {
        allocator.free(tid.base.primitive);
        allocator.free(tid.mods.inner_mods);
        tid.base = .{ .primitive = try allocator.dupe(u8, "string") };
        tid.mods.inner_mods = "";
    }
    tid.qual = try resolvePhantom(allocator, phantom_str, tid.base, writing_mod, graph);
    return tid;
}

fn resolvePhantom(
    allocator: std.mem.Allocator,
    phantom_str: ?[]const u8,
    base: BaseId,
    writing_mod: ModuleId,
    graph: *const ModuleGraph,
) !?QualId {
    const ph = phantom_str orelse return null;
    var parsed = phantom_parser.PhantomState.parse(allocator, ph) catch return null;
    defer parsed.deinit(allocator);
    switch (parsed) {
        .concrete => |c| {
            var state_module: ModuleId = writing_mod;
            var unresolved: ?[]const u8 = null;
            if (c.module_path) |mp| {
                if (graph.resolveQualifier(writing_mod, mp)) |tm| {
                    state_module = tm;
                } else {
                    unresolved = try allocator.dupe(u8, mp);
                }
            } else if (base == .nominal) {
                // A bare state scopes to the base type's own module.
                state_module = base.nominal.module;
            }
            var classes = try std.ArrayList([]const u8).initCapacity(allocator, c.classes.len);
            for (c.classes) |cl| try classes.append(allocator, try allocator.dupe(u8, cl));
            const owned = sortDedupClasses(try classes.toOwnedSlice(allocator));
            return QualId{
                .state_module = state_module,
                .unresolved_module = unresolved,
                .state_name = try allocator.dupe(u8, c.name),
                .classes = owned,
            };
        },
        .state_union => |u| {
            // A union resolves to the FIRST member's module for identity
            // purposes (union members share a home in practice; member-level
            // matching lives in phantomMatchesParam).
            if (u.members.len == 0) return null;
            const c = u.members[0];
            var state_module: ModuleId = writing_mod;
            var unresolved: ?[]const u8 = null;
            if (c.module_path) |mp| {
                if (graph.resolveQualifier(writing_mod, mp)) |tm| {
                    state_module = tm;
                } else {
                    unresolved = try allocator.dupe(u8, mp);
                }
            } else if (base == .nominal) {
                state_module = base.nominal.module;
            }
            var classes = try std.ArrayList([]const u8).initCapacity(allocator, c.classes.len);
            for (c.classes) |cl| try classes.append(allocator, try allocator.dupe(u8, cl));
            const owned = sortDedupClasses(try classes.toOwnedSlice(allocator));
            return QualId{
                .state_module = state_module,
                .unresolved_module = unresolved,
                .state_name = try allocator.dupe(u8, c.name),
                .classes = owned,
            };
        },
        .variable => |v| {
            // State variables carry no concrete module; identity is the name.
            return QualId{
                .state_module = writing_mod,
                .state_name = try std.fmt.allocPrint(allocator, "{s}'{s}", .{ v.name, v.constraints orelse "" }),
            };
        },
    }
}

/// Sort `classes` and return the deduplicated prefix (the tail past the
/// returned length is still owned by the caller's slice).
fn sortDedupClasses(classes: [][]const u8) [][]const u8 {
    std.mem.sort([]const u8, classes, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    if (classes.len == 0) return classes;
    var out: usize = 1;
    for (classes[1..]) |c| {
        if (!std.mem.eql(u8, c, classes[out - 1])) {
            classes[out] = c;
            out += 1;
        }
    }
    return classes[0..out];
}

fn classesHave(classes: []const []const u8, class: []const u8) bool {
    for (classes) |c| {
        if (std.mem.eql(u8, c, class)) return true;
    }
    return false;
}

/// Two primitive spellings of the same identity: `string` and `[]const u8`
/// are one type (`const string = []const u8`).
fn primitivesEql(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    const str_equiv = std.mem.eql(u8, a, "string") or std.mem.eql(u8, b, "string");
    if (str_equiv) {
        const other = if (std.mem.eql(u8, a, "string")) b else a;
        if (std.mem.eql(u8, other, "[]const u8") or std.mem.eql(u8, other, "[]u8")) return true;
    }
    return false;
}

/// Type identity INCLUDING the modifier stack — `*Handle` and `Handle` are
/// different types. (bare-base comparison when you need it: compare
/// `tid.base` tags directly.)
pub fn baseEql(a: TypeId, b: TypeId) bool {
    if (!modsEql(a.mods, b.mods)) return false;
    return baseOnlyEql(a, b);
}

/// The base comparison alone (no modifier check).
pub fn baseOnlyEql(a: TypeId, b: TypeId) bool {
    if (@intFromEnum(a.base) != @intFromEnum(b.base)) {
        // nominal vs unresolved_nominal can still agree when the unresolved
        // spelling matches the resolved module's name — conservative: false.
        return false;
    }
    switch (a.base) {
        .primitive => |pa| return primitivesEql(pa, b.base.primitive),
        .nominal => |na| return na.module == b.base.nominal.module and std.mem.eql(u8, na.name, b.base.nominal.name),
        .unresolved_nominal => |ua| return namesMatchSep(ua.module_spelling, b.base.unresolved_nominal.module_spelling) and std.mem.eql(u8, ua.name, b.base.unresolved_nominal.name),
        .record => |ra| return std.mem.eql(u8, ra, b.base.record),
    }
}

fn modsEql(a: Modifiers, b: Modifiers) bool {
    return a.is_optional == b.is_optional and std.mem.eql(u8, a.inner_mods, b.inner_mods);
}

/// Fill relation: `provided` may sit where `expected` is declared. An
/// optional wrap is the only slack, and only when allowed.
pub fn baseCanFill(provided: TypeId, expected: TypeId, allow_optional_wrap: bool) bool {
    if (!baseOnlyEql(provided, expected)) return false;
    if (modsEql(provided.mods, expected.mods)) return true;
    // `*T` fills `?*T` when optional wrapping is allowed — never the reverse.
    if (allow_optional_wrap and expected.mods.is_optional and !provided.mods.is_optional and
        std.mem.eql(u8, provided.mods.inner_mods, expected.mods.inner_mods))
        return true;
    return false;
}

pub fn qualEql(a: ?QualId, b: ?QualId) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    const qa = a.?;
    const qb = b.?;
    if (qa.state_module != qb.state_module) return false;
    if (!std.mem.eql(u8, qa.state_name, qb.state_name)) return false;
    const ua = qa.unresolved_module;
    const ub = qb.unresolved_module;
    if ((ua == null) != (ub == null)) return false;
    if (ua != null and !std.mem.eql(u8, ua.?, ub.?)) return false;
    if (qa.classes.len != qb.classes.len) return false;
    for (qa.classes, qb.classes) |ca, cb| {
        if (!std.mem.eql(u8, ca, cb)) return false;
    }
    return true;
}

pub fn eql(a: TypeId, b: TypeId) bool {
    return baseEql(a, b) and modsEql(a.mods, b.mods) and qualEql(a.qual, b.qual);
}

/// Phantom-parameter fill: does `provided_qual` satisfy a parameter whose
/// phantom is `expected_phantom_raw` on `expected_base` written by
/// `expected_writing_mod`?
pub fn phantomMatchesParam(
    allocator: std.mem.Allocator,
    provided_qual: ?QualId,
    expected_phantom_raw: ?[]const u8,
    expected_base: TypeId,
    expected_writing_mod: ModuleId,
    graph: *const ModuleGraph,
) !bool {
    // A plain parameter accepts ONLY an unqualified value.
    const raw = expected_phantom_raw orelse return provided_qual == null;

    var parsed = phantom_parser.PhantomState.parse(allocator, raw) catch return false;
    defer parsed.deinit(allocator);

    const provided_scoped = if (provided_qual) |q| classesHave(q.classes, "scoped") else false;

    switch (parsed) {
        .variable => {
            // A state variable is a shape constraint; exact binding stays in
            // the semantic checker. A scoped provided state still requires an
            // expected @scoped — variables carry no classes, so refuse.
            if (provided_scoped) return false;
            return provided_qual != null;
        },
        .concrete => |ec| {
            const expected_scoped = ec.hasClass("scoped");
            // `<*>` / `<*@scoped>` — the wildcard borrow accepts any state,
            // subject to confinement. `<!*>` can never be produced here
            // (parser refuses) but a consume-marked wildcard never
            // borrow-matches either.
            if (std.mem.eql(u8, ec.name, "*")) {
                if (ec.consumes_obligation) return false;
                if (provided_scoped and !expected_scoped) return false;
                return true;
            }
            const q = provided_qual orelse return false;
            if (provided_scoped and !expected_scoped) return false;
            // Module identity: expected's module spelling resolves in the
            // EXPECTED writer's context; bare scopes to expected_base's home.
            var expected_mod: ModuleId = expected_writing_mod;
            if (ec.module_path) |mp| {
                expected_mod = graph.resolveQualifier(expected_writing_mod, mp) orelse {
                    // Unresolvable spelling: compare raw normalized spelling.
                    const qunres = q.unresolved_module orelse return false;
                    return namesMatchSep(qunres, mp) and std.mem.eql(u8, q.state_name, ec.name);
                };
            } else if (expected_base.base == .nominal) {
                expected_mod = expected_base.base.nominal.module;
            }
            if (q.unresolved_module != null) return false;
            return q.state_module == expected_mod and std.mem.eql(u8, q.state_name, ec.name);
        },
        .state_union => |u| {
            // A union matches when ANY member matches; a `*` member is the
            // wildcard borrow.
            for (u.members) |member| {
                if (std.mem.eql(u8, member.name, "*")) {
                    if (!member.consumes_obligation and !(provided_scoped and !member.hasClass("scoped"))) {
                        return true;
                    }
                    continue;
                }
                var buf = std.ArrayList(u8).empty;
                defer buf.deinit(allocator);
                if (member.consumes_obligation) try buf.append(allocator, '!');
                if (member.module_path) |mp| {
                    try buf.appendSlice(allocator, mp);
                    try buf.append(allocator, ':');
                }
                try buf.appendSlice(allocator, member.name);
                for (member.classes) |cl| {
                    try buf.append(allocator, '@');
                    try buf.appendSlice(allocator, cl);
                }
                if (try phantomMatchesParam(allocator, provided_qual, buf.items, expected_base, expected_writing_mod, graph)) {
                    return true;
                }
            }
            return false;
        },
    }
}

/// `<mod:state>` is redundant when the qualifier restates the base type's own
/// module — `*a/db:Tx<b/db:active>` under an `a/db`/`b/db` alias pair.
pub fn isRedundantPhantomQualifier(
    base: TypeId,
    raw_phantom: []const u8,
    writing_mod: ModuleId,
    graph: *const ModuleGraph,
) bool {
    if (base.base != .nominal) return false;
    const target = base.base.nominal.module;
    // Find the phantom's module qualifier: the LAST `:` not followed by
    // whitespace, inside a union-free concrete spelling.
    var ph = std.mem.trim(u8, raw_phantom, " \t");
    if (ph.len > 0 and ph[0] == '!') ph = ph[1..];
    const colon = std.mem.lastIndexOfScalar(u8, ph, ':') orelse return false;
    var start = colon;
    while (start > 0) {
        const c = ph[start - 1];
        const is_path_char = std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '/' or c == '.';
        if (!is_path_char) break;
        start -= 1;
    }
    if (start == colon) return false;
    const spelling = ph[start..colon];
    const resolved = graph.resolveQualifier(writing_mod, spelling) orelse return false;
    return resolved == target;
}

/// Slash-canon display of a resolved type: `*app/alpha:Handle`,
/// `?*const input:Store`. Used for diagnostics that must read the way the
/// writer would spell the qualified form.
pub fn formatBaseDisplay(
    allocator: std.mem.Allocator,
    base: BaseId,
    mods: Modifiers,
    graph: *const ModuleGraph,
) ![]u8 {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);
    if (mods.is_optional) try out.append(allocator, '?');
    try out.appendSlice(allocator, mods.inner_mods);
    if (std.mem.endsWith(u8, mods.inner_mods, "const")) try out.append(allocator, ' ');
    switch (base) {
        .primitive => |p| try out.appendSlice(allocator, p),
        .nominal => |n| {
            if (n.module == MAIN_MODULE_ID) {
                try out.appendSlice(allocator, n.name);
            } else {
                const dn = try graph.displayName(allocator, n.module);
                defer allocator.free(dn);
                try out.appendSlice(allocator, dn);
                try out.append(allocator, ':');
                try out.appendSlice(allocator, n.name);
            }
        },
        .unresolved_nominal => |u| {
            try out.appendSlice(allocator, u.module_spelling);
            try out.append(allocator, ':');
            try out.appendSlice(allocator, u.name);
        },
        .record => |r| try out.appendSlice(allocator, r),
    }
    return try out.toOwnedSlice(allocator);
}
