const std = @import("std");
const ast = @import("ast");
const lexer = @import("lexer");

/// Check if a proc body is syntactically pure (contains only flows, no host code)
pub fn checkSyntacticPurity(body: []const u8) bool {
    // Split body into lines and check each one
    var lines = std.mem.tokenizeAny(u8, body, "\n");
    while (lines.next()) |line| {
        const trimmed = lexer.trim(line);
        
        // Skip empty lines and comments
        if (trimmed.len == 0) continue;
        if (lexer.startsWith(trimmed, "//")) continue;
        
        // Check if line is a flow (starts with ~) or continuation (starts with |)
        if (!lexer.startsWith(trimmed, "~") and !lexer.startsWith(trimmed, "|")) {
            // Found non-flow code - proc is not pure
            return false;
        }
    }
    
    // All non-empty, non-comment lines are flows or continuations - proc is pure!
    return true;
}

/// Check if annotations contain a specific annotation
pub fn hasAnnotation(annotations: []const []const u8, annotation: []const u8) bool {
    for (annotations) |ann| {
        if (std.mem.eql(u8, ann, annotation)) {
            return true;
        }
    }
    return false;
}

/// Convert a DottedPath to its qualified spelling: `mq:a.b` when the path
/// carries a module qualifier, `a.b` otherwise — the same `mq:path` form
/// dead_strip's used-set and the comptime scan match on.
pub fn pathToString(allocator: std.mem.Allocator, path: ast.DottedPath) ![]const u8 {
    return path.qualifiedAlloc(allocator);
}

/// Metadata key for a declaration: the path's own qualifier wins; when it
/// carries none but the decl sits inside a `module_decl`, the module's
/// `logical_name` stands in — `logical:a.b`. Without this, every member of
/// every module collided on its bare segments.
pub fn declKey(allocator: std.mem.Allocator, path: ast.DottedPath, enclosing_module: ?[]const u8) ![]const u8 {
    if (path.module_qualifier) |mq| {
        if (mq.len > 0) return path.qualifiedAlloc(allocator);
    }
    const name = enclosing_module orelse return path.qualifiedAlloc(allocator);
    if (name.len == 0) return path.qualifiedAlloc(allocator);
    const segs = try std.mem.join(allocator, ".", path.segments);
    defer allocator.free(segs);
    return std.fmt.allocPrint(allocator, "{s}:{s}", .{ name, segs });
}
