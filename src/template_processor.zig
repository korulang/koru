// Template processor pass.
//
// One mode: PER-CALL. A proc annotated `[template]` is a template: its body
// is rendered per invocation with call-site captured args in the Liquid
// context and spliced inline at the call site. The build-language variant
// stays in the bar — `~[template]proc foo|zig`, `~[template]proc foo|js` —
// so the variant slot keeps its one meaning ("which build/impl"), and the
// declaration kind lives in the annotation.
//
// This is the spelling ruling of 2026-08-16 (docs/TEMPLATE_SPELLING.md): the
// former variant-slot spellings (a `template` tag in the `|`-chain, incl.
// `template(once)`) put a declaration kind in the variant slot, and the
// per-decl one-shot mode (zero users anywhere) is removed with them.

const std = @import("std");
const ast = @import("ast");
const liquid = @import("liquid");
const log = @import("log");
const errors = @import("errors");
const struct_literal = @import("struct_literal");
const codegen_utils = @import("codegen_utils");

const TEMPLATE_ANNOTATION = "template";

/// Emit `error[<code>]: <message>` with a `-->` caret on the invoking flow's
/// location, then fail the compile. The shared exit for template-render
/// diagnostics: every refusal lands on the author's call site, not on text
/// the backend would be the first to see.
fn emitLocatedDiagAndExit(code: errors.ErrorCode, location: errors.SourceLocation, message: []const u8) noreturn {
    std.debug.print("error[{s}]: {s}\n  --> {s}:{d}:{d}\n", .{
        @tagName(code),
        message,
        location.file,
        location.line,
        location.column,
    });
    std.process.exit(1);
}

/// A `{% comp error %}` reached during template rendering is a template-author
/// contract violation (e.g. a required branch the consumer didn't provide).
/// Surface it as a located Koru diagnostic (KORU120) pointing at the source
/// the template was rendered for, then fail the compile cleanly — never let
/// the host language's downstream error be the one the user sees.
fn emitCompErrorAndExit(location: errors.SourceLocation, message: []const u8) noreturn {
    emitLocatedDiagAndExit(.KORU120, location, message);
}

/// An `{% if %}` / `{% unless %}` condition the template engine cannot parse
/// (KORU125). The failure this replaces was silent: the whole condition text was
/// taken as one variable NAME, so it missed, read as false, and rendered the
/// `{% else %}` branch forever — the guarded branch sat there looking live while
/// being dead code. Teach the grammar at the point of the mistake.
fn emitInvalidConditionAndExit(location: errors.SourceLocation, condition: []const u8) noreturn {
    std.debug.print(
        \\error[{s}]: template condition `{s}` is not something `{{% if %}}` can evaluate
        \\  --> {s}:{d}:{d}
        \\
        \\  a condition is a bare key, or two operands compared with `==` / `!=`:
        \\      {{% if arm.guard %}}              key is truthy (missing key = false)
        \\      {{% if arm.guard != "" %}}        key is bound and non-empty
        \\      {{% if node.kind == "call" %}}    key equals a literal
        \\
        \\  an operand is a key or a "quoted literal". `and`, `or`, `>` and filters
        \\  are not part of the grammar — restructure with nested tags, or move the
        \\  decision into the Zig side that builds the context.
        \\
    , .{
        @tagName(errors.ErrorCode.KORU125),
        condition,
        location.file,
        location.line,
        location.column,
    });
    std.process.exit(1);
}

/// A `js_lower`/`cs_lower` filter refused a builtin — the render-time twin of
/// the emitter's own refusal. Emitted here because the filter's raw error
/// otherwise propagates to the stage proc's `catch unreachable` and the
/// backend panics: a refusal is a diagnostic, not a signal death.
fn emitUnsupportedBuiltinAndExit(location: errors.SourceLocation, name: []const u8, lang: []const u8) noreturn {
    std.debug.print(
        \\error[{s}]: template builtin '@{s}' has no {s} lowering
        \\  --> {s}:{d}:{d}
        \\
        \\  a per-call template spliced a Koru builtin the target's lowering
        \\  table does not cover. The tables are `lowerBuiltin` (js) and
        \\  `lowerCsBuiltin` (cs) in codegen_utils.zig — either the builtin
        \\  needs a row there, or the template needs a host-native spelling.
        \\
    , .{
        @tagName(errors.ErrorCode.KORU120),
        name,
        lang,
        location.file,
        location.line,
        location.column,
    });
    std.process.exit(1);
}

/// A `[template]` proc's parse filter refused the invocation's Source text —
/// e.g. `const { … }` carrying a malformed field entry (nameless, valueless,
/// fused for want of a comma, a name bound twice). Surface it as a located
/// Koru diagnostic (KORU176) on the invoking flow, then fail the compile
/// cleanly — never let the host backend be the first to see a field list the
/// shared field-list rules would have refused.
fn emitMalformedFieldListAndExit(location: errors.SourceLocation, message: []const u8) noreturn {
    emitLocatedDiagAndExit(.KORU176, location, message);
}

/// Index of a top-level `..` (range operator) in `s` — one not nested inside
/// `()`/`[]`/`{}` (so a slice like `buf[0..n]` is NOT seen as a range). Null if
/// there is no top-level range. The "simplified ranges for JS" classifier; the
/// richer Zig-subset translator is the deferred follow-up (docs/PARSER_PALETTE.md §8.4).
fn findTopLevelRange(s: []const u8) ?usize {
    var depth: i32 = 0;
    var i: usize = 0;
    while (i + 1 < s.len) : (i += 1) {
        switch (s[i]) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => depth -= 1,
            '.' => if (depth == 0 and s[i + 1] == '.') return i,
            else => {},
        }
    }
    return null;
}

/// `parse_range(expr)` filter: classify an iterable expression as a range.
/// Returns a record node `{ is_range, lo, hi }` the `~[template]proc for|js` body
/// branches on — a range becomes a JS counting loop, anything else stays a
/// `for…of`. This is the simplified-range path that unblocks cross-target `~for`
/// (140_014); it deliberately handles only `LO..HI`, leaving array literals etc.
/// to flow through verbatim (which already works for JS-shaped iterables).
fn parseRangeFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    const s = std.mem.trim(u8, args[0].string, " \t");

    const node = try allocator.create(liquid.Context);
    node.* = liquid.Context.init(allocator);
    if (findTopLevelRange(s)) |idx| {
        try node.put("is_range", .{ .boolean = true });
        try node.put("lo", .{ .string = std.mem.trim(u8, s[0..idx], " \t") });
        try node.put("hi", .{ .string = std.mem.trim(u8, s[idx + 2 ..], " \t") });
    } else {
        try node.put("is_range", .{ .boolean = false });
    }
    return liquid.Value{ .record = node };
}

/// `parse_array(expr)` filter: classify a c_lowered iterable as an inline
/// array literal `&?[_]T{…}` / `&?[N]T{…}`. Returns `{ is_array_literal,
/// is_array, ctype, elems }`: `is_array_literal` marks the SHAPE (so the
/// `for|c` template can name the refusal rather than mint a `__koru_len`
/// marker on garbage text); `is_array` adds that `cTypeOf` resolved the
/// element type — a record/proto/other element stays `is_array=false` and
/// the template emits a named `__koru_c_refuse_*` marker. `elems` is the
/// already-c_lowered interior, spliced verbatim.
fn parseArrayFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    var s = std.mem.trim(u8, args[0].string, " \t");
    const node = try allocator.create(liquid.Context);
    node.* = liquid.Context.init(allocator);
    var is_literal = false;
    var ctype: []const u8 = "";
    var elems: []const u8 = "";

    blk: {
        if (s.len > 0 and s[0] == '&') s = std.mem.trimLeft(u8, s[1..], " \t");
        if (s.len < 4 or s[0] != '[') break :blk;
        const close = std.mem.indexOfScalar(u8, s, ']') orelse break :blk;
        const size = s[1..close];
        var size_ok = size.len == 0 or std.mem.eql(u8, size, "_");
        if (!size_ok) {
            size_ok = true;
            for (size) |d| {
                if (d < '0' or d > '9') {
                    size_ok = false;
                    break;
                }
            }
        }
        if (!size_ok) break :blk;
        var j = close + 1;
        while (j < s.len and (s[j] == ' ' or s[j] == '\t')) j += 1;
        const tstart = j;
        while (j < s.len and (codegen_utils.exprIdentChar(s[j]) or s[j] == '.')) j += 1;
        const elem_ty = s[tstart..j];
        if (elem_ty.len == 0) break :blk;
        while (j < s.len and (s[j] == ' ' or s[j] == '\t')) j += 1;
        if (j >= s.len or s[j] != '{') break :blk;
        const open = j;
        var depth: usize = 0;
        var quote: ?u8 = null;
        var skip = false;
        var end: ?usize = null;
        for (s[open..], 0..) |ch, k| {
            if (skip) {
                skip = false;
                continue;
            }
            if (quote) |q| {
                if (ch == '\\') {
                    skip = true;
                } else if (ch == q) quote = null;
                continue;
            }
            if (ch == '"' or ch == '\'') {
                quote = ch;
            } else if (ch == '{') {
                depth += 1;
            } else if (ch == '}') {
                depth -= 1;
                if (depth == 0) {
                    end = open + k;
                    break;
                }
            }
        }
        const close_brace = end orelse break :blk;
        if (std.mem.trim(u8, s[close_brace + 1 ..], " \t").len != 0) break :blk;
        is_literal = true;
        elems = std.mem.trim(u8, s[open + 1 .. close_brace], " \t");
        ctype = codegen_utils.cTypeOf(elem_ty) orelse "";
    }

    try node.put("is_array_literal", .{ .boolean = is_literal });
    try node.put("is_array", .{ .boolean = is_literal and ctype.len > 0 });
    try node.put("ctype", .{ .string = ctype });
    try node.put("elems", .{ .string = elems });
    return liquid.Value{ .record = node };
}

/// `js_lower(expr)` filter: run an expression through the JS target's
/// Koru-expression lowering (`lowerKoruExpr` .js/.koru_expr) so Zig-spelled
/// terms — `if (c) a else b`, `*%`, `@builtins` — arrive as JavaScript in
/// template splices that emit their argument verbatim (the `for|js` range
/// bounds, the `for…of` iterable, `keep`). A refused builtin propagates as a
/// render failure — loudly, not as unlowered text spliced downstream.
fn jsLowerFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    var d = codegen_utils.LowerDiag{};
    const s = codegen_utils.lowerKoruExpr(allocator, args[0].string, .js, .koru_expr, &d) catch |err| {
        if (err == error.UnsupportedBuiltin) lower_diag = .{ .name = d.unknown_builtin, .lang = "js" };
        return err;
    };
    return liquid.Value{ .string = s };
}

/// `cs_lower(expr)` filter: the `cs` target's twin of `js_lower` — a
/// Zig-spelled term in a `|cs` template splice arrives as C# or fails loudly
/// (a builtin the cs arm does not know is a render failure, not silent text).
fn csLowerFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    var d = codegen_utils.LowerDiag{};
    const s = codegen_utils.lowerKoruExpr(allocator, args[0].string, .cs, .koru_expr, &d) catch |err| {
        if (err == error.UnsupportedBuiltin) lower_diag = .{ .name = d.unknown_builtin, .lang = "cs" };
        return err;
    };
    return liquid.Value{ .string = s };
}

/// `c_lower(expr)` filter: the `c` target's twin of `js_lower` — a
/// Zig-spelled term in a `|c` template splice arrives as C or fails loudly.
fn cLowerFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    var d = codegen_utils.LowerDiag{};
    const s = codegen_utils.lowerKoruExpr(allocator, args[0].string, .c, .koru_expr, &d) catch |err| {
        if (err == error.UnsupportedBuiltin) lower_diag = .{ .name = d.unknown_builtin, .lang = "c" };
        return err;
    };
    return liquid.Value{ .string = s };
}

/// Return the index of the next top-level `,` (or end / closing `}`) at or
/// after `start`, treating `{}`/`()`/`[]` nesting and `"…"` string literals as
/// opaque. Mirrors codegen_utils.parseValue's depth tracking — the value of a
/// field runs until the next separator that isn't inside a nested construct.
fn scanValueEnd(s: []const u8, start: usize) usize {
    var i = start;
    var brace: usize = 0;
    var paren: usize = 0;
    var bracket: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"') {
            i += 1;
            while (i < s.len and s[i] != '"') : (i += 1) {
                if (s[i] == '\\' and i + 1 < s.len) i += 1;
            }
            continue; // i lands on the closing quote; loop's i+=1 steps past it
        }
        switch (c) {
            '{' => brace += 1,
            '}' => {
                if (brace == 0) break; // closing brace of an unstripped struct → end
                brace -= 1;
            },
            '(' => paren += 1,
            ')' => if (paren > 0) {
                paren -= 1;
            },
            '[' => bracket += 1,
            ']' => if (bracket > 0) {
                bracket -= 1;
            },
            // A top-level `,` OR newline ends a field. Newlines inside a nested
            // construct (a multi-line struct value) are protected by depth, so a
            // value may still span lines when braced — only an unnested newline
            // separates fields (the canonical `const { … }` block shape).
            ',', '\n', '\r' => if (brace == 0 and paren == 0 and bracket == 0) break,
            else => {},
        }
    }
    return i;
}

/// Koru-native base types — a bounded, defined set (mirrors the units-of-measure
/// scope guard). Only these are recognized as a `value[type]` annotation; anything
/// else in a trailing `[…]` (array literals `[1,2,3]`, indexing) is left in the value.
/// The `value[type]` annotation parser lives in struct_literal (the projector
/// module) — `const`'s filter here and `capture`'s seed builder both call THAT
/// single implementation, so the two lowerings cannot drift.
const peelBaseType = struct_literal.peelBaseType;

/// Infer the Zig element type of a homogeneous array-literal body from its
/// first element: a string literal ⇒ `[]const u8`, an integer literal ⇒ `i64`.
/// Returns null when it can't tell (empty or mixed/other) — the caller then
/// leaves the value verbatim and Zig reports the real error loudly.
fn inferElemType(inner: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, inner, " \t\n\r");
    if (t.len == 0) return null;
    if (t[0] == '"') return "[]const u8";
    if (t[0] == '-' or std.ascii.isDigit(t[0])) return "i64";
    return null;
}

/// C spelling of a `const {}` field's declaration type. The optional Koru
/// `[type]` annotation maps onto the fragment's C types; absent an annotation
/// the literal itself says (string -> char*, bool -> int, else long long).
/// Returns null for what the fragment cannot spell (arrays, records, unknown
/// annotations) — the caller renders the emitter's refuse marker.
fn cConstFieldType(value: []const u8, type_ann: []const u8) ?[]const u8 {
    if (type_ann.len > 0) {
        const map = .{
            .{ "i8", "signed char" },      .{ "i16", "short" },
            .{ "i32", "long" },           .{ "i64", "long long" },
            .{ "u8", "unsigned char" },   .{ "u16", "unsigned short" },
            .{ "u32", "unsigned long" },  .{ "u64", "unsigned long long" },
            .{ "usize", "size_t" },       .{ "isize", "ptrdiff_t" },
            .{ "f32", "float" },          .{ "f64", "double" },
            .{ "bool", "int" },
        };
        inline for (map) |m| if (std.mem.eql(u8, type_ann, m[0])) return m[1];
        return null;
    }
    const v = std.mem.trim(u8, value, " \t\n\r");
    if (v.len == 0) return null;
    if (v[0] == '"') return "const char *";
    if (std.mem.eql(u8, v, "true") or std.mem.eql(u8, v, "false")) return "int";
    if (v[0] == '-' or std.ascii.isDigit(v[0])) return "long long";
    return null;
}

/// Render a `const {}` field value for the ZIG target. Three cases, same parser
/// the JS variant uses so they can't drift on what a "value" is:
///   • array literal `[a, b, c]` → `[_]<elem>{ a, b, c }` (elem from the
///     `[type]` annotation if present, else inferred). Koru/JS `[...]` syntax
///     is NOT valid Zig, so this is the lowering that makes pure-`.k` const
///     arrays compile at all.
///   • typed scalar `42[i32]`    → `@as(i32, 42)`
///   • everything else           → verbatim (strings, bools, bare numbers)
fn renderZigConstValue(allocator: std.mem.Allocator, value: []const u8, type_ann: []const u8) ![]const u8 {
    const v = std.mem.trim(u8, value, " \t\n\r");
    if (v.len >= 2 and v[0] == '[' and v[v.len - 1] == ']') {
        const inner = std.mem.trim(u8, v[1 .. v.len - 1], " \t\n\r");
        const elem = if (type_ann.len > 0) type_ann else (inferElemType(inner) orelse return allocator.dupe(u8, v));
        return std.fmt.allocPrint(allocator, "[_]{s}{{ {s} }}", .{ elem, inner });
    }
    if (type_ann.len > 0) return std.fmt.allocPrint(allocator, "@as({s}, {s})", .{ type_ann, v });
    return allocator.dupe(u8, v);
}

/// The rendered refusal message for the field-list error `parse_fields` is
/// currently raising. A liquid filter's signature is `(allocator, args)` — no
/// diagnostic channel — so the described text waits here for the render call
/// site, the frame that owns the invocation's location. Set only on refusal;
/// cleared at the top of each render. Cold path: an error exits the compile.
var field_list_diag: ?[]const u8 = null;

/// Stash twin of field_list_diag, for the `js_lower`/`cs_lower` filters: when
/// the lowering refuses a builtin, the filter stashes the name and target so
/// the render catch can emit a located diagnostic. Without it the raw error
/// reaches the stage proc's `catch unreachable` and the backend SIGABRTs —
/// measured on 230_006's `for|cs` bound, which panicked instead of refusing.
var lower_diag: ?struct { name: []const u8, lang: []const u8 } = null;

/// Raise a field-list `err`, stashing the diagnostic text for the render call
/// site. `describeErrorIn` is not reused wholesale: it re-derives fragments
/// under struct_literal's comma-only grammar, while `const` splits on newlines
/// too — so the fragment (the fused line, the twice-bound name) is named by
/// THIS parser at the refusal site, keeping the family's wording identical.
fn refuseFieldList(msg: []const u8, err: struct_literal.ParseError) struct_literal.ParseError {
    field_list_diag = msg;
    return err;
}

/// `parse_fields(struct_text)` filter: split a brace-optional Koru field list
/// (`name: "X", count: 42[i32]`, or `{ … }`, comma- OR newline-separated) into an
/// array of `{ name, value, type }` record nodes the template iterates with
/// `{% for f in fields %}`. `type` is the OPTIONAL Koru-native base-type annotation
/// (`42[i32]` → value "42", type "i32"); empty when absent. The per-target template
/// branches on `{% if f.type %}` to emit `@as(i32, 42)` (Zig) vs `42` (JS) — the
/// annotation is the first thing that genuinely DIVERGES between the variants. Both
/// `|zig` and `|js` call THIS single parser, so the lowerings cannot drift. The
/// input is a Source's `.text`, so the caller has location context for diagnostics.
///
/// Malformed entries REFUSE with the shared field-list error set
/// (`struct_literal.ParseError` — NamelessField / TypelessField / MissingComma
/// / DuplicateField), never silently drop: a malformed entry used to end the
/// list at the `break`, which either emitted half the declaration the author
/// wrote or pasted the fused text into a `const` decl for the Zig backend to
/// reject. Newline remains a separator here — unlike `struct_literal`'s
/// comma-only grammar, `const { … }`'s canonical block shape is one field per
/// line, so the fused-field detector runs on each VALUE, not the list.
fn parseFieldsFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    const input = std.mem.trim(u8, args[0].string, " \t\n\r");
    // Accept the field list with or without wrapping braces.
    const body = if (input.len >= 2 and input[0] == '{' and input[input.len - 1] == '}')
        std.mem.trim(u8, input[1 .. input.len - 1], " \t\n\r")
    else
        input;

    var nodes: std.ArrayList(*liquid.Context) = .empty;
    var seen = std.StringHashMap(void).init(allocator);

    var i: usize = 0;
    while (i < body.len) {
        // Skip whitespace and field separators (`,` or newline).
        while (i < body.len and (body[i] == ' ' or body[i] == '\t' or
            body[i] == '\n' or body[i] == '\r' or body[i] == ',')) i += 1;
        if (i >= body.len) break;

        // Field name (identifier). Anything else here is an entry with no
        // name — `: value`, or a token that was never a field.
        const name_start = i;
        while (i < body.len and (std.ascii.isAlphanumeric(body[i]) or body[i] == '_')) i += 1;
        const field_name = body[name_start..i];
        if (field_name.len == 0)
            return refuseFieldList(struct_literal.describeError(error.NamelessField), error.NamelessField);
        // One binding per name — a second `a:` would emit a duplicate const.
        if (seen.contains(field_name))
            return refuseFieldList(
                std.fmt.allocPrint(allocator, "field '{s}' is bound twice — a field list takes each name once", .{field_name}) catch
                    struct_literal.describeError(error.DuplicateField),
                error.DuplicateField);
        try seen.put(field_name, {});

        // Skip whitespace, require `:`. A bare `name` is a field that dropped
        // its value — const has no pun (there is nothing at container scope
        // to pun FROM), so `x` and `x:` are the same refusal.
        while (i < body.len and (body[i] == ' ' or body[i] == '\t')) i += 1;
        if (i >= body.len or body[i] != ':')
            return refuseFieldList(struct_literal.describeError(error.TypelessField), error.TypelessField);
        i += 1;
        while (i < body.len and (body[i] == ' ' or body[i] == '\t')) i += 1;

        // Value runs until the next top-level separator.
        const value_start = i;
        i = scanValueEnd(body, i);
        const field_value = std.mem.trim(u8, body[value_start..i], " \t\n\r");
        if (field_value.len == 0)
            return refuseFieldList(struct_literal.describeError(error.TypelessField), error.TypelessField);
        // `a: v b: w` on one line fused two fields for want of a comma — the
        // shared boundary detector names the line that began the second field.
        if (struct_literal.fusedFieldLine(field_value)) |fused|
            return refuseFieldList(
                std.fmt.allocPrint(allocator, "missing comma — '{s}' began a new field but was read as part of the field above it; separate fields with commas", .{fused}) catch
                    struct_literal.describeError(error.MissingComma),
                error.MissingComma);
        const peeled = peelBaseType(field_value);

        const node = try allocator.create(liquid.Context);
        node.* = liquid.Context.init(allocator);
        try node.put("name", .{ .string = field_name });
        try node.put("value", .{ .string = peeled.value });
        try node.put("type", .{ .string = peeled.type });
        // `zig`: the value lowered for the Zig target (array literals → `[_]T{…}`,
        // typed scalars → `@as(T, v)`). JS keeps using `value` verbatim.
        const zig_rendered = renderZigConstValue(allocator, peeled.value, peeled.type) catch peeled.value;
        try node.put("zig", .{ .string = zig_rendered });

        // `ctype`/`cval` for the |c variant: a C declaration needs a type,
        // which the JS/Zig splices never had to say. The refuse markers are
        // text the C emitter names as KORU047 — a const a template cannot
        // lower is a named refusal, not an ill-formed declaration.
        const ctype = cConstFieldType(peeled.value, peeled.type) orelse "__koru_c_refuse_const_type";
        const cval = codegen_utils.lowerKoruExpr(allocator, peeled.value, .c, .koru_expr, null) catch "__koru_c_refuse_const_value";
        try node.put("ctype", .{ .string = ctype });
        try node.put("cval", .{ .string = cval });
        try nodes.append(allocator, node);
    }

    return liquid.Value{ .array = try nodes.toOwnedSlice(allocator) };
}

/// Minimal integer-expression evaluator for comprehension `keep` guards. Supports
/// the bound variable, integer literals, `+ - * / %`, comparisons (`== != < <= >
/// >=` -> 1/0), `&& ||`, unary `! -`, parentheses, and the `gcd(a, b)` builtin —
/// the coprimality test the prime-sieve wheel needs. Returns null on any parse
/// error (caller treats it as a malformed comprehension). This is REAL comptime
/// evaluation in Zig — the sanctioned regex->DFA path — not string substitution.
const GuardEval = struct {
    s: []const u8,
    i: usize,
    var_name: []const u8,
    x: i64,

    fn eval(s: []const u8, var_name: []const u8, x: i64) ?i64 {
        var ge = GuardEval{ .s = s, .i = 0, .var_name = var_name, .x = x };
        const v = ge.pOr() orelse return null;
        ge.ws();
        if (ge.i != ge.s.len) return null; // trailing junk = malformed
        return v;
    }

    fn ws(self: *GuardEval) void {
        while (self.i < self.s.len and (self.s[self.i] == ' ' or self.s[self.i] == '\t')) self.i += 1;
    }
    fn eat(self: *GuardEval, tok: []const u8) bool {
        self.ws();
        if (self.i + tok.len <= self.s.len and std.mem.eql(u8, self.s[self.i .. self.i + tok.len], tok)) {
            self.i += tok.len;
            return true;
        }
        return false;
    }
    fn pOr(self: *GuardEval) ?i64 {
        var l = self.pAnd() orelse return null;
        while (self.eat("||")) {
            const r = self.pAnd() orelse return null;
            l = if (l != 0 or r != 0) 1 else 0;
        }
        return l;
    }
    fn pAnd(self: *GuardEval) ?i64 {
        var l = self.pCmp() orelse return null;
        while (self.eat("&&")) {
            const r = self.pCmp() orelse return null;
            l = if (l != 0 and r != 0) 1 else 0;
        }
        return l;
    }
    fn pCmp(self: *GuardEval) ?i64 {
        const l = self.pAdd() orelse return null;
        if (self.eat("==")) return if (l == (self.pAdd() orelse return null)) 1 else 0;
        if (self.eat("!=")) return if (l != (self.pAdd() orelse return null)) 1 else 0;
        if (self.eat("<=")) return if (l <= (self.pAdd() orelse return null)) 1 else 0;
        if (self.eat(">=")) return if (l >= (self.pAdd() orelse return null)) 1 else 0;
        if (self.eat("<")) return if (l < (self.pAdd() orelse return null)) 1 else 0;
        if (self.eat(">")) return if (l > (self.pAdd() orelse return null)) 1 else 0;
        return l;
    }
    fn pAdd(self: *GuardEval) ?i64 {
        var l = self.pMul() orelse return null;
        while (true) {
            if (self.eat("+")) {
                l += self.pMul() orelse return null;
            } else if (self.eat("-")) {
                l -= self.pMul() orelse return null;
            } else break;
        }
        return l;
    }
    fn pMul(self: *GuardEval) ?i64 {
        var l = self.pUnary() orelse return null;
        while (true) {
            if (self.eat("*")) {
                l *= self.pUnary() orelse return null;
            } else if (self.eat("/")) {
                const r = self.pUnary() orelse return null;
                if (r == 0) return null;
                l = @divTrunc(l, r);
            } else if (self.eat("%")) {
                const r = self.pUnary() orelse return null;
                if (r == 0) return null;
                l = @mod(l, r);
            } else break;
        }
        return l;
    }
    fn pUnary(self: *GuardEval) ?i64 {
        if (self.eat("!")) return if ((self.pUnary() orelse return null) == 0) 1 else 0;
        if (self.eat("-")) return -(self.pUnary() orelse return null);
        return self.pPrimary();
    }
    fn pPrimary(self: *GuardEval) ?i64 {
        if (self.eat("(")) {
            const v = self.pOr() orelse return null;
            if (!self.eat(")")) return null;
            return v;
        }
        if (self.eat("gcd")) {
            if (!self.eat("(")) return null;
            const a = self.pOr() orelse return null;
            if (!self.eat(",")) return null;
            const b = self.pOr() orelse return null;
            if (!self.eat(")")) return null;
            return gcd(a, b);
        }
        self.ws();
        // Bound variable (identifier matching the generator's var name).
        if (self.i < self.s.len and (std.ascii.isAlphabetic(self.s[self.i]) or self.s[self.i] == '_')) {
            const start = self.i;
            while (self.i < self.s.len and (std.ascii.isAlphanumeric(self.s[self.i]) or self.s[self.i] == '_')) self.i += 1;
            const ident = self.s[start..self.i];
            if (std.mem.eql(u8, ident, self.var_name)) return self.x;
            return null; // unknown identifier — malformed for v1
        }
        // Integer literal.
        const start = self.i;
        while (self.i < self.s.len and std.ascii.isDigit(self.s[self.i])) self.i += 1;
        if (self.i == start) return null;
        return std.fmt.parseInt(i64, self.s[start..self.i], 10) catch null;
    }
    fn gcd(a_: i64, b_: i64) i64 {
        var a = if (a_ < 0) -a_ else a_;
        var b = if (b_ < 0) -b_ else b_;
        while (b != 0) {
            const t = b;
            b = @mod(a, b);
            a = t;
        }
        return a;
    }
};

/// `table_from(comprehension_text)` filter: EVALUATE a v1 comprehension
/// `<var> over <lo>..<hi>` at COMPILE TIME into the list of integer values it
/// generates, returned as `{ v }` records the template bakes into a const table
/// (`{% for r in table_from(source) %}{{ r.v }}, {% endfor %}`). Upper-exclusive,
/// matching the sieve's `for(2..1001)`. This is the regex->DFA move generalized
/// from strings to data: a restricted, closed comprehension read at comptime and
/// lowered to a native table. The COMPUTATION here is real Zig integer iteration —
/// the banned shortcut is FAKING the table via string-substitution, never using a
/// template to EMIT a table a real evaluator computed. Both `|zig` and `|js`
/// variants call THIS one filter, so the two lowerings cannot drift.
/// The result of evaluating a comprehension: the generated values, the period (the
/// range's upper bound, used by the gap table's cyclic wraparound), and the element
/// type the table bakes to (`i64` by default; `x: usize over …` types it).
const Comprehension = struct { values: []i64, period: i64, elem_type: []const u8 };

/// Shared comptime evaluator for the `<var> over <lo>..<hi> [| keep <guard>]`
/// comprehension grammar. The single source of truth both `table_from` and
/// `table_gaps` (and future reduces) lower through — so the language has ONE
/// evaluator, not one per surface. (Inhale phase: it lives here as a filter helper;
/// the cohesion pass may re-home it to its own module behind this same interface.)
fn evalComprehension(allocator: std.mem.Allocator, raw: []const u8) anyerror!Comprehension {
    var input = std.mem.trim(u8, raw, " \t\n\r");
    // The block interior may arrive with or without wrapping braces.
    if (input.len >= 2 and input[0] == '{' and input[input.len - 1] == '}') {
        input = std.mem.trim(u8, input[1 .. input.len - 1], " \t\n\r");
    }
    // An optional `| keep <guard>` clause filters the generated values; the guard
    // is an integer expression over the bound variable, evaluated at COMPILE TIME.
    var gen_part = input;
    var guard: ?[]const u8 = null;
    if (std.mem.indexOf(u8, input, "| keep ")) |kidx| {
        gen_part = std.mem.trim(u8, input[0..kidx], " \t\n\r");
        guard = std.mem.trim(u8, input[kidx + "| keep ".len ..], " \t\n\r");
    }

    const over_kw = " over ";
    const over_idx = std.mem.indexOf(u8, gen_part, over_kw) orelse return error.BadArgs;
    // The bound variable, with an optional `: <type>` annotation that types the
    // baked table (`x: usize over …` -> `[_]usize{…}`; default `i64`).
    const before_over = std.mem.trim(u8, gen_part[0..over_idx], " \t");
    var var_name = before_over;
    var elem_type: []const u8 = "i64";
    if (std.mem.indexOfScalar(u8, before_over, ':')) |ci| {
        var_name = std.mem.trim(u8, before_over[0..ci], " \t");
        elem_type = std.mem.trim(u8, before_over[ci + 1 ..], " \t");
    }
    const gen = std.mem.trim(u8, gen_part[over_idx + over_kw.len ..], " \t\n\r");
    const dotdot = findTopLevelRange(gen) orelse return error.BadArgs;
    const lo = std.fmt.parseInt(i64, std.mem.trim(u8, gen[0..dotdot], " \t"), 10) catch return error.BadArgs;
    const hi = std.fmt.parseInt(i64, std.mem.trim(u8, gen[dotdot + 2 ..], " \t"), 10) catch return error.BadArgs;

    var vals: std.ArrayList(i64) = .empty;
    var x = lo;
    while (x < hi) : (x += 1) { // upper-exclusive, matching `for(2..1001)`
        if (guard) |g| {
            const keep = GuardEval.eval(g, var_name, x) orelse return error.BadArgs;
            if (keep == 0) continue;
        }
        try vals.append(allocator, x);
    }
    return .{ .values = try vals.toOwnedSlice(allocator), .period = hi, .elem_type = elem_type };
}

/// `table_type(comprehension)`: the element type the table bakes to (default `i64`),
/// so the `|zig` template can write `[_]<type>{…}`. The `|js` template ignores it.
fn tableTypeFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    const c = try evalComprehension(allocator, args[0].string);
    return liquid.Value{ .string = c.elem_type };
}

/// Wrap a list of integers as `{ v }` records for the template's `{% for %}`.
fn valuesToRecords(allocator: std.mem.Allocator, values: []const i64) anyerror!liquid.Value {
    var nodes: std.ArrayList(*liquid.Context) = .empty;
    for (values) |v| {
        const node = try allocator.create(liquid.Context);
        node.* = liquid.Context.init(allocator);
        try node.put("v", .{ .string = try std.fmt.allocPrint(allocator, "{d}", .{v}) });
        try nodes.append(allocator, node);
    }
    return liquid.Value{ .array = try nodes.toOwnedSlice(allocator) };
}

fn tableFromFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    const c = try evalComprehension(allocator, args[0].string);
    return valuesToRecords(allocator, c.values);
}

/// `table_gaps(comprehension)`: the CYCLIC differences between consecutive
/// generated values — the residue-gap sequence a wheel sieve walks. The last gap
/// wraps to the first value one period on (`values[0] + period - values[last]`),
/// so the k gaps tile exactly one turn and sum to the period. For the mod-6 wheel
/// [1,5] over period 6: gaps [4, 2] (sum 6). This is the table `primesieve.cpp`
/// hand-writes for the big wheels — here it's derived at compile time.
fn tableGapsFilter(allocator: std.mem.Allocator, args: []const liquid.Value) anyerror!liquid.Value {
    if (args.len != 1 or args[0] != .string) return error.BadArgs;
    const c = try evalComprehension(allocator, args[0].string);
    if (c.values.len == 0) return liquid.Value{ .array = &.{} };
    const gaps = try allocator.alloc(i64, c.values.len);
    for (c.values, 0..) |v, i| {
        const next = if (i + 1 < c.values.len) c.values[i + 1] else c.values[0] + c.period;
        gaps[i] = next - v;
    }
    return valuesToRecords(allocator, gaps);
}

/// Run the per-call template pass: each invocation of a `[template]` proc
/// gets its template body rendered with that call's captured args, the result
/// stored on the flow's `inline_body` so the emitter inlines it instead of
/// calling a handler. (The former `template(once)` per-decl variant and its
/// variant-slot spelling are gone with the ruling.)
/// each invocation site gets its template body rendered with that call's
/// captured args, the result stored on the flow's `inline_body` so the
/// emitter inlines it instead of calling a handler.
pub fn processTemplateProcs(
    program: *const ast.Program,
    allocator: std.mem.Allocator,
    build_lang: []const u8,
) !void {
    const items = @constCast(program.items);
    try processPerCallInvocations(items, items, build_lang, allocator);
}

/// Walk all flows, rendering per-call templates at the invocation site.
/// `all_items` is the full program root (for cross-module proc lookup);
/// `items` is the scope currently being walked.
fn processPerCallInvocations(
    all_items: []ast.Item,
    items: []ast.Item,
    build_lang: []const u8,
    allocator: std.mem.Allocator,
) !void {
    for (items) |*item| {
        switch (item.*) {
            .flow => |*flow| try maybeRenderPerCall(all_items, flow, build_lang, allocator),
            .module_decl => |*md| try processPerCallInvocations(all_items, @constCast(md.items), build_lang, allocator),
            else => {},
        }
    }
}

/// The build language, for the few places a per-call template render produces
/// HOST text rather than target-agnostic structure.
///
/// Most of what a template renders is shared: a dispatch cascade, a loop body, a
/// substituted arg. What is NOT shared is anything that has to be *spelled* in
/// the host — declarations and host builtins. Two renders qualify today, and
/// both are keyed on this one enum rather than growing per-target siblings:
///
///   `{{ binds }}` — `cond`'s binder preamble (buildCondBinds). Zig needs
///                   `.{ .f = v }` anon-struct syntax, `: T` annotations and
///                   `_ = &v;` unused-suppression; JS needs none of the three.
///   `~if(<arm>)`  — the optional-arm PRESENCE test
///                   (presenceRewriteTemplateArg). Zig asks the handler type
///                   `@hasDecl(__H, "arm")`; JS asks the handler object
///                   `H.arm !== undefined`.
///
/// "Two" is a claim, put here to be falsified cheaply. Falsify it by finding a
/// render that emits host syntax without consulting a HostLang.
///
/// One BOUNDED blind spot in that falsification, in js_emitter (js-gap-a
/// 31f3aa2a; unmerged at the time of writing, so the spelling is theirs to
/// correct, not mine to assert): `Emitter.writeHostText` translates Zig host
/// BUILTINS out of rendered template text on the way to JS —
/// `writeHostBuiltin` holds the exhaustive set (`@as`/`@intCast`/`@truncate`
/// and the other identity casts, `@divTrunc`/`@divFloor`/`@rem`/`@mod`,
/// `@min`/`@max`/`@abs`/`@sqrt`). That is the emitter cleaning up after a
/// target-blind path, not a third site here, so the count survives.
///
/// What it costs: a third site emitting one of THOSE builtins runs correctly on
/// JS and shows no symptom, so a green JS test is weak evidence over exactly
/// that list. It is not weak evidence in general — any other `@name(` reaching
/// the JS emitter is REFUSED with UnsupportedConstruct rather than passed
/// through, so an unmodelled builtin from a third site fails loudly at compile
/// time. Read the renders when the suspect is in the list above; trust the
/// compiler otherwise.
///
/// A fourth target reaching here is walled upstream: a render only happens after
/// selectPerCallTemplateProc found a `~[template]proc <name>|<build_lang>` proc, and
/// only `zig`, `js`, and `cs` declare any — KORU121 refuses every other lang first.
const HostLang = enum {
    zig,
    js,
    cs,

    fn of(build_lang: []const u8) HostLang {
        if (std.mem.eql(u8, build_lang, "js")) return .js;
        if (std.mem.eql(u8, build_lang, "cs")) return .cs;
        return .zig;
    }
};

/// Lower a Koru scrutinee expression to a host value. A struct literal
/// (`{ value: n }`) becomes a Zig anonymous struct (`.{ .value = n, }`) or a JS
/// object literal (`{ value: n, }`) via the single struct-literal parser;
/// anything else (a bare identifier `k`, an arithmetic expr) is already shaped
/// for either host and passes through verbatim. Used to materialize a `cond`
/// scrutinee before an arm destructures/binds it.
fn lowerScrutinee(allocator: std.mem.Allocator, text: []const u8, host: HostLang) ![]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t\n\r");
    if (trimmed.len < 2 or trimmed[0] != '{' or trimmed[trimmed.len - 1] != '}') return text;
    const fields = struct_literal.parseFields(allocator, trimmed) catch return text;
    var buf: std.ArrayList(u8) = .empty;
    try buf.appendSlice(allocator, switch (host) {
        .zig => ".{ ",
        .js => "{ ",
        .cs => "new { ",
    });
    for (fields) |f| {
        if (host == .zig) try buf.appendSlice(allocator, ".");
        try buf.appendSlice(allocator, f.name);
        try buf.appendSlice(allocator, switch (host) {
            .zig, .cs => " = ",
            .js => ": ",
        });
        try buf.appendSlice(allocator, f.value);
        try buf.appendSlice(allocator, ", ");
    }
    try buf.appendSlice(allocator, "}");
    return buf.toOwnedSlice(allocator);
}

/// Append `const <name>[: <type>] = <prefix>.<name>;` per named destructure leaf
/// (recursing into nested sub-shapes), skipping `_` slots. String-building twin
/// of emitter_helpers.emitDestructureConsts.
///
/// `seen`, when given, is a name set shared across the arms of one dispatch:
/// the binders are hoisted into ONE scope (see `buildCondBinds`), so a name two
/// arms both bind must be declared once. Both bind the same field of the same
/// scrutinee, so the single declaration is the same value either arm would see.
///
/// Two pieces are Zig-only and dropped on the JS host: the `: <type>`
/// representation annotation (JS consts carry no type), and the `_ = &<name>;`
/// unused-suppression (Zig refuses an unused const; JS does not, and `_ = &x;`
/// is not even parseable there).
fn appendDestructureConsts(
    allocator: std.mem.Allocator,
    buf: *std.ArrayList(u8),
    fields: []const ast.DestructureField,
    prefix: []const u8,
    seen: ?*std.StringHashMap(void),
    host: HostLang,
) !void {
    for (fields) |f| {
        if (std.mem.eql(u8, f.name, "_")) continue;
        if (seen) |s| {
            if (s.contains(f.name)) continue;
            try s.put(f.name, {});
        }
        // C# `const` demands a compile-time constant — its local binding is `var`.
        try buf.appendSlice(allocator, if (host == .cs) "var " else "const ");
        try buf.appendSlice(allocator, f.name);
        if (host == .zig) {
            if (f.type_text) |t| {
                try buf.appendSlice(allocator, ": ");
                try buf.appendSlice(allocator, t);
            }
        }
        try buf.appendSlice(allocator, " = ");
        try buf.appendSlice(allocator, prefix);
        try buf.appendSlice(allocator, ".");
        try buf.appendSlice(allocator, f.path);
        try buf.appendSlice(allocator, ";");
        if (host == .zig) {
            try buf.appendSlice(allocator, " _ = &");
            try buf.appendSlice(allocator, f.name);
            try buf.appendSlice(allocator, ";");
        }
        try buf.appendSlice(allocator, " ");
    }
}

/// Build the host binder preamble for a whole `cond`: one `const` per distinct
/// arm binder (`c <name>` scalar, `c { field }` destructure), bound to the
/// scrutinee, emitted ONCE ahead of the dispatch as `{{ binds }}`.
///
/// Hoisted, not per-arm, because a first-match dispatch is an `if / else if`
/// CASCADE: each arm's `when` guard sits in the cascade's condition position,
/// where the binder it names must already be in scope. Binding inside the arm
/// body — where the guard cannot see it — is what forced `cond` to emit N
/// independent blocks instead, and independent blocks all run (`320_138`).
///
/// Distinct-by-NAME: arms routinely reuse one binder (`| c k when …` ×5), and
/// every arm binds the same scrutinee, so one declaration serves all of them.
/// Returns "" when nothing binds — a `_` catch-all, or an `~if`/`~for` terminal
/// with no scrutinee to bind. Cond arms reuse the payload-less terminal marker,
/// so — unlike an effect splice, whose call arg the emitter binds — the
/// scrutinee is threaded in here.
fn buildCondBinds(
    allocator: std.mem.Allocator,
    conts: []const ast.Continuation,
    scrutinee: []const u8,
    host: HostLang,
) ![]const u8 {
    if (scrutinee.len == 0) return "";
    var buf: std.ArrayList(u8) = .empty;
    var seen = std.StringHashMap(void).init(allocator);
    defer seen.deinit();

    for (conts) |cont| {
        if (cont.branch.len == 0) continue;
        // Destructure binder (`c { field, ... }`): materialize the scrutinee once
        // to a site-unique temp, then one `const <field> = <tmp>.<field>;` per leaf.
        if (cont.destructure.len > 0) {
            const s_host = try lowerScrutinee(allocator, scrutinee, host);
            const tmp = try std.fmt.allocPrint(allocator, "__koru_cond_s_{d}_{d}", .{ cont.location.line, cont.location.column });
            try buf.appendSlice(allocator, if (host == .cs) "var " else "const ");
            try buf.appendSlice(allocator, tmp);
            try buf.appendSlice(allocator, " = ");
            try buf.appendSlice(allocator, s_host);
            try buf.appendSlice(allocator, ";");
            // Zig-only: the temp is read only by the per-leaf consts below, and
            // Zig refuses an unused const. JS has no such rule, and `_ = &x;`
            // does not parse there.
            if (host == .zig) {
                try buf.appendSlice(allocator, " _ = &");
                try buf.appendSlice(allocator, tmp);
                try buf.appendSlice(allocator, ";");
            }
            try buf.appendSlice(allocator, " ");
            try appendDestructureConsts(allocator, &buf, cont.destructure, tmp, &seen, host);
            continue;
        }
        // Scalar binder (`c v`): bind the whole scrutinee. `_`/empty = no binder.
        const b = cont.binding orelse continue;
        if (b.len == 0 or std.mem.eql(u8, b, "_")) continue;
        // The scrutinee expression IS the binder name (`cond(k) | c k …`): the
        // name is already in scope, so `const k = k;` would self-shadow. Use it
        // as-is — the binder is a no-op. Mirrors the effect splice's same guard
        // in emitter_helpers. BOTH hosts need this: Zig rejects the shadow at
        // compile time, JS throws a TDZ ReferenceError at run time.
        if (std.mem.eql(u8, std.mem.trim(u8, scrutinee, " \t\n\r"), b)) continue;
        if (seen.contains(b)) continue;
        try seen.put(b, {});
        const s_host = try lowerScrutinee(allocator, scrutinee, host);
        try buf.appendSlice(allocator, switch (host) {
            .zig => try std.fmt.allocPrint(allocator, "const {s} = {s}; _ = &{s}; ", .{ b, s_host, b }),
            .js => try std.fmt.allocPrint(allocator, "const {s} = {s}; ", .{ b, s_host }),
            .cs => try std.fmt.allocPrint(allocator, "var {s} = {s}; ", .{ b, s_host }),
        });
    }
    return buf.toOwnedSlice(allocator);
}

/// [parallel] partition spec collection — the capture transform has already
/// dissolved `captured { f: expr }` into `.assignment` nodes whose `target`
/// is the cell var. Under `[parallel]` each written cell becomes a per-chunk
/// partial, so the walk collects (cell, written-field, expr) triples out of
/// the continuation subtree. Only nodes are inspected; terminal arms never
/// reach this walk (the caller filters them — they run after the join and
/// write the real cell).
/// One partitioned cell: `real` is the outer cell var the join combines
/// into; `fields` are the written fields with per-field fold legality.
const ParallelCellSpec = struct {
    real: []const u8,
    fields: std.ArrayList(*liquid.Context),
};

/// Identifier-boundary rewrite of `from` → `to` inside expression text,
/// skipping string/char literals. Used to point a captured write's RHS at
/// the worker-local cell.
fn renameCellRef(allocator: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    if (from.len == 0 or std.mem.eql(u8, from, to)) return text;
    var out = try std.ArrayList(u8).initCapacity(allocator, text.len + 16);
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == '"' or ch == '\'') {
            try out.append(allocator, ch);
            i += 1;
            while (i < text.len and text[i] != ch) {
                try out.append(allocator, text[i]);
                if (text[i] == '\\' and i + 1 < text.len) {
                    i += 1;
                    try out.append(allocator, text[i]);
                }
                i += 1;
            }
            if (i < text.len) {
                try out.append(allocator, text[i]);
                i += 1;
            }
            continue;
        }
        const left_ok = i == 0 or !(std.ascii.isAlphanumeric(text[i - 1]) or text[i - 1] == '_');
        if (left_ok and std.mem.startsWith(u8, text[i..], from)) {
            const after = i + from.len;
            if (after >= text.len or !(std.ascii.isAlphanumeric(text[after]) or text[after] == '_')) {
                try out.appendSlice(allocator, to);
                i = after;
                continue;
            }
        }
        try out.append(allocator, ch);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

/// Identifier-boundary retarget of `from` → `to` across every expression text
/// under `cont` — invocation args, assignment field exprs, bare expression/
/// inline_code steps, and arm guards. Used to point a [parallel] worker body
/// at the rebound env name (`__koru_parenv_<n>`): the outer name is both
/// invisible and unshadowable inside `run`, so the body must spell the local.
fn renameEnvRefs(
    allocator: std.mem.Allocator,
    cont: *const ast.Continuation,
    from: []const u8,
    to: []const u8,
) !void {
    if (cont.condition) |cond| {
        @constCast(&cont.condition).* = try renameCellRef(allocator, cond, from, to);
        // Stale parse of the ORIGINAL text must not survive — downstream
        // re-parses from text.
        @constCast(&cont.condition_expr).* = null;
    }
    if (cont.node) |*step| {
        switch (step.*) {
            .invocation => |*inv| {
                for (@constCast(inv.args)) |*a| {
                    a.value = try renameCellRef(allocator, a.value, from, to);
                    // Stale parse of the ORIGINAL text must not survive —
                    // downstream re-parses from text.
                    a.parsed_expression = null;
                }
            },
            .label_with_invocation => |*li| {
                for (@constCast(li.invocation.args)) |*a| {
                    a.value = try renameCellRef(allocator, a.value, from, to);
                    // Stale parse of the ORIGINAL text must not survive —
                    // downstream re-parses from text.
                    a.parsed_expression = null;
                }
            },
            .assignment => |*asgn| {
                for (@constCast(asgn.fields)) |*f| {
                    if (f.expression_str) |e| {
                        f.expression_str = try renameCellRef(allocator, e, from, to);
                        // Stale parse of the ORIGINAL text must not survive —
                        // downstream re-parses from text.
                        f.expression = null;
                    }
                }
            },
            .expression, .inline_code => {
                const cur: *[]const u8 = switch (step.*) {
                    .expression => @constCast(&step.expression),
                    .inline_code => @constCast(&step.inline_code),
                    else => unreachable,
                };
                cur.* = try renameCellRef(allocator, cur.*, from, to);
            },
            .conditional => |*cond| {
                @constCast(&cond.condition).* = try renameCellRef(allocator, cond.condition, from, to);
                // Stale parse of the ORIGINAL text must not survive —
                // downstream re-parses from text.
                @constCast(&cond.condition_expr).* = null;
                for (@constCast(cond.branches)) |*br| {
                    for (@constCast(br.body)) |*bc| {
                        try renameEnvRefs(allocator, bc, from, to);
                    }
                }
            },
            else => {},
        }
    }
    for (@constCast(cont.continuations)) |*nested| {
        try renameEnvRefs(allocator, nested, from, to);
    }
}

fn collectParallelCells(
    allocator: std.mem.Allocator,
    cont: *const ast.Continuation,
    cells: *std.StringArrayHashMap(ParallelCellSpec),
    in_branch: bool,
) !void {
    if (cont.node) |*step| {
        switch (step.*) {
            // A [parallel] scope cannot nest inside a [parallel] body —
            // the lowering emits one worker fn per for, and a second
            // fork inside it reaches Zig as shadow/member errors on
            // names the author never wrote (400_233). Same wall whether
            // the nested scope sits under a conditional arm or inline.
            .invocation => |*inv| {
                for (inv.annotations) |ann| {
                    if (std.mem.eql(u8, ann, "parallel")) {
                        emitLocatedDiagAndExit(.KORU212, cont.location, std.fmt.allocPrint(allocator, "[parallel]for: a [parallel] scope cannot nest inside a [parallel] body — the worker fn emits no second fork; hoist the inner [parallel] out of the loop or drop the annotation", .{}) catch "[parallel]for: a [parallel] scope cannot nest inside a [parallel] body — drop the inner annotation");
                    }
                }
            },
            .label_with_invocation => |*li| {
                for (li.invocation.annotations) |ann| {
                    if (std.mem.eql(u8, ann, "parallel")) {
                        emitLocatedDiagAndExit(.KORU212, cont.location, std.fmt.allocPrint(allocator, "[parallel]for: a [parallel] scope cannot nest inside a [parallel] body — the worker fn emits no second fork; hoist the inner [parallel] out of the loop or drop the annotation", .{}) catch "[parallel]for: a [parallel] scope cannot nest inside a [parallel] body — drop the inner annotation");
                    }
                }
            },
            // Conditional/switch/foreach arms carry their bodies on the
            // NODE, not the continuation — an earlier walk only saw
            // `cont.continuations`, so a write inside an arm was neither
            // classified nor retargeted and reached the worker fn as a
            // reference to a cell Zig cannot see (400_234). Collecting
            // them is a ruling the partition hasn't made; refuse loudly.
            .conditional => |*cond| {
                for (cond.branches) |*br| {
                    for (br.body) |*bc| try collectParallelCells(allocator, bc, cells, true);
                }
            },
            .switch_result => |*sr| {
                for (sr.branches) |*br| {
                    for (br.body) |*bc| try collectParallelCells(allocator, bc, cells, true);
                }
            },
            .foreach => |*fe| {
                for (fe.branches) |*br| {
                    for (br.body) |*bc| try collectParallelCells(allocator, bc, cells, true);
                }
            },
            .assignment => {
                if (in_branch) {
                    emitLocatedDiagAndExit(.KORU212, cont.location, std.fmt.allocPrint(allocator, "[parallel]for: a `captured` write inside a conditional arm cannot be partitioned — the combine law is proved per field on the body's own steps; hoist the write out of the arm or drop [parallel]", .{}) catch "[parallel]for: a `captured` write inside a conditional arm cannot be partitioned — drop [parallel]");
                }
                {
            const asgn = @constCast(&step.assignment);
            // Writes under [parallel] retarget to a synthesized worker-local
            // name (`__koru_parcell_<cell>`): inside the spawned worker fn the
            // user's cell name can't be rebound (Zig's no-shadow rule) nor
            // referenced (namespace boundary), so the partition locals carry
            // a fresh name while `real` stays the outer cell the join
            // combines into. The retarget mutates the node the emitter will
            // resolve — the continuations slice IS the live AST (the same one
            // inlined_link resolves against).
            const real = if (std.mem.startsWith(u8, asgn.target, "__koru_parcell_"))
                asgn.target["__koru_parcell_".len..]
            else
                asgn.target;
            const par_name = try std.fmt.allocPrint(allocator, "__koru_parcell_{s}", .{real});
            for (asgn.fields) |f| {
                const expr = f.expression_str orelse "";
                const gop = try cells.getOrPut(par_name);
                if (!gop.found_existing) {
                    gop.value_ptr.* = .{ .real = real, .fields = .empty };
                }
                var dup = false;
                for (gop.value_ptr.fields.items) |fc| {
                    if (fc.get("name")) |v| {
                        if (v == .string and std.mem.eql(u8, v.string, f.name)) {
                            dup = true;
                            break;
                        }
                    }
                }
                if (dup) {
                    // The partition replays ONE combine per field — a
                    // second write composes something no single fold
                    // proves (`acc+i` then `acc*2` miscombines, 400_231),
                    // and the check cannot tell a benign composition
                    // from a wrong one. Refuse, never dedupe-skip.
                    emitLocatedDiagAndExit(.KORU212, cont.location, std.fmt.allocPrint(allocator, "[parallel]for: second write to `{s}.{s}` under [parallel] — the join replays one combine per field; fold the writes into a single `captured {{ … }}` expression or drop [parallel]", .{ real, f.name }) catch "[parallel]for: a second write to the same capture field is not a provable fold — drop [parallel]");
                }
                const fc = try allocator.create(liquid.Context);
                fc.* = liquid.Context.init(allocator);
                // The fold law is classified against whatever name the
                // expression references NOW — the user's cell name on first
                // render, the worker name on a re-render of an
                // already-retargeted node. `op == 0` means no provable
                // combine: the field refuses rather than miscombines.
                const law = classifyCellWrite(allocator, expr, asgn.target, f.name);
                if (law.op == 0) {
                    // Refuse here, at Koru level, before the rendered
                    // @compileError would be Zig's word on our rule.
                    emitLocatedDiagAndExit(.KORU212, cont.location, std.fmt.allocPrint(allocator, "[parallel]for: `{s}` is not a provably additive write to `{s}.{s}` — partition needs a combine law (provable monoid); write `{s}: {s}.{s} + <expr>` (or `*` / `@rem` fold) or drop [parallel]", .{ expr, real, f.name, f.name, real, f.name }) catch "[parallel]for: a captured write is not a provably additive write — drop [parallel]");
                }
                try fc.put("name", .{ .string = f.name });
                try fc.put("expr", .{ .string = expr });
                try fc.put("ok", .{ .string = if (law.op != 0) "1" else "" });
                try fc.put("init", .{ .string = law.init });
                try fc.put("op", .{ .string = if (law.op == '*') "*" else if (law.op == '+') "+" else "" });
                try fc.put("wrap", .{ .string = law.wrap });
                try gop.value_ptr.fields.append(allocator, fc);
            }
            // Retarget the node's target and cell references so the emitted
            // write hits the worker-local cell, not the (invisible) outer one.
            if (!std.mem.eql(u8, asgn.target, par_name)) {
                for (@constCast(asgn.fields)) |*f| {
                    if (f.expression_str) |e| {
                        f.expression_str = try renameCellRef(allocator, e, real, par_name);
                        // Stale parse of the ORIGINAL text must not survive —
                        // downstream re-parses from text.
                        f.expression = null;
                    }
                }
                asgn.target = par_name;
            }
                }
            },
            else => {},
        }
    }
    for (cont.continuations) |*nested| try collectParallelCells(allocator, nested, cells, in_branch);
}

/// The monoid combine law a `cell.f = <expr>` write proves, or none.
/// `op` is the join operator, `init` the identity the worker's partial
/// starts from, `wrap` an optional `@rem(<modulus>)` tail — `@rem` around
/// a `+`/`*` fold is still a monoid (mod-add / mod-mul are associative),
/// so `a.acc = @rem(a.acc + p, M)` partitions as `rem`-modulated `+=` and
/// `a.acc = @rem(a.acc * i, M)` as rem-modulated `*=`.
const FoldLaw = struct {
    op: u8 = 0,
    init: []const u8 = "0",
    wrap: []const u8 = "",
};

/// Identifier-boundary mention of `name` inside `text`, skipping
/// string/char literals — the same boundary rule `renameCellRef` rewrites
/// by. Used to prove a fold's non-cell operand is cell-free.
fn exprMentionsName(text: []const u8, name: []const u8) bool {
    if (name.len == 0) return false;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == '"' or ch == '\'') {
            i += 1;
            while (i < text.len and text[i] != ch) {
                if (text[i] == '\\' and i + 1 < text.len) i += 1;
                i += 1;
            }
            if (i < text.len) i += 1;
            continue;
        }
        const left_ok = i == 0 or !(std.ascii.isAlphanumeric(text[i - 1]) or text[i - 1] == '_');
        if (left_ok and std.mem.startsWith(u8, text[i..], name)) {
            const after = i + name.len;
            if (after >= text.len or !(std.ascii.isAlphanumeric(text[after]) or text[after] == '_')) return true;
        }
        i += 1;
    }
    return false;
}

const FoldSplit = struct { op: u8, rest: []const u8 };

/// Is `inner` shaped `cellRef <op> rest` or `rest <op> cellRef` at the top
/// level? Returns the op byte plus the non-cell operand text, or null. The
/// cell's own field must be a direct operand of the OUTERMOST op in the
/// remaining text — `a.acc + p` and `p + a.acc` qualify,
/// `a.acc * (x + y)` and bare `p` do not.
fn splitFoldOp(inner: []const u8, cellRef: []const u8) ?FoldSplit {
    if (std.mem.startsWith(u8, inner, cellRef)) {
        const rest = std.mem.trimLeft(u8, inner[cellRef.len..], " \t");
        if (rest.len >= 2 and rest[0] == '+' and rest[1] != '+' and rest[1] != '=') return .{ .op = '+', .rest = std.mem.trim(u8, rest[1..], " \t") };
        if (rest.len >= 2 and rest[0] == '*' and rest[1] != '*') return .{ .op = '*', .rest = std.mem.trim(u8, rest[1..], " \t") };
    }
    if (std.mem.endsWith(u8, inner, cellRef)) {
        const pre = std.mem.trimRight(u8, inner[0 .. inner.len - cellRef.len], " \t");
        if (pre.len >= 2 and pre[pre.len - 1] == '+' and pre[pre.len - 2] != '+' and pre[pre.len - 2] != '=') return .{ .op = '+', .rest = std.mem.trim(u8, pre[0 .. pre.len - 1], " \t") };
        if (pre.len >= 2 and pre[pre.len - 1] == '*' and pre[pre.len - 2] != '*') return .{ .op = '*', .rest = std.mem.trim(u8, pre[0 .. pre.len - 1], " \t") };
    }
    return null;
}

/// The `@rem` modulus must be loop-invariant — the join replays it after
/// the workers finish, where item bindings don't exist. Peel `@as(<ty>,
/// <x>)` / `@intCast(<x>)` shells and require the leaf to be a numeric
/// literal (`1000000007` qualifies; `i` or any bound name refuses —
/// josephus's `@rem(acc+7, i)` is a per-item modulus, not a fold wrap).
fn wrapLeafIsLiteral(wrap: []const u8) bool {
    var t = std.mem.trim(u8, wrap, " \t");
    while (true) {
        var shell: ?[]const u8 = null;
        if (std.mem.startsWith(u8, t, "@as(")) {
            shell = t[4 .. t.len - 1];
            // `@as(<ty>, <x>)` — leaf is after the last top-level comma.
            var depth: usize = 1;
            var comma: usize = 0;
            var i: usize = 0;
            while (i < shell.?.len) : (i += 1) {
                switch (shell.?[i]) {
                    '(', '[', '{' => depth += 1,
                    ')', ']', '}' => depth -|= 1,
                    ',' => {
                        if (depth == 1) comma = i;
                    },
                    else => {},
                }
            }
            t = std.mem.trim(u8, shell.?[comma + 1 ..], " \t");
            continue;
        }
        if (std.mem.startsWith(u8, t, "@intCast(")) {
            shell = t[9 .. t.len - 1];
            t = std.mem.trim(u8, shell.?, " \t");
            continue;
        }
        break;
    }
    if (t.len == 0) return false;
    for (t) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

/// Classify `cell.f = <expr>`: peel an optional outer `@rem(<x>, <K>)`
/// wrapper, then require the remaining text to be a `<cell.f> <op> rest`
/// (or mirrored) top-level fold. Anything else gets `op == 0` — the
/// refusal the template turns into a @compileError. Conservative by
/// design: a shape the check can't see is refused, not miscombined.
fn classifyCellWrite(allocator: std.mem.Allocator, expr: []const u8, target: []const u8, field: []const u8) FoldLaw {
    const t = std.mem.trim(u8, expr, " \t\n\r");
    var inner = t;
    var wrap: []const u8 = "";
    if (std.mem.startsWith(u8, t, "@rem(")) {
        var depth: usize = 1;
        var comma: ?usize = null;
        var close: ?usize = null;
        var i: usize = 5;
        while (i < t.len) : (i += 1) {
            switch (t[i]) {
                '(', '[', '{' => depth += 1,
                ')', ']', '}' => {
                    depth -|= 1;
                    if (depth == 0) {
                        close = i;
                        break;
                    }
                },
                ',' => {
                    if (depth == 1) comma = i;
                },
                else => {},
            }
        }
        if (close != null and close.? == t.len - 1 and comma != null) {
            inner = std.mem.trim(u8, t[5 .. comma.?], " \t");
            wrap = std.mem.trim(u8, t[comma.? + 1 .. close.?], " \t");
            if (!wrapLeafIsLiteral(wrap)) return .{};
        } else {
            return .{};
        }
    }
    const cell_ref = std.fmt.allocPrint(allocator, "{s}.{s}", .{ target, field }) catch return .{};
    const split = splitFoldOp(inner, cell_ref) orelse return .{};
    // The non-cell operand may not read the folded field again —
    // `acc + i*acc` keeps the fold's top-level shape while its `e_i`
    // secretly depends on the accumulator, so the join's `+=` replays a
    // write that was never a fold (serial 9! vs a silently dead cell,
    // 400_230). A sibling-field read (`a.other`) stays legal: unwritten
    // fields inherit the fork's value.
    if (exprMentionsName(split.rest, cell_ref)) return .{};
    return .{ .op = split.op, .init = if (split.op == '*') "1" else "0", .wrap = wrap };
}

/// `for(lo..hi)` under `[parallel]` splits the range arithmetically — a
/// 200k-item fold can't afford to materialize N first. Detect a bare `lo..hi`
/// (the `..` at nesting depth 0); anything else materializes as before.
fn rangeBoundForZig(allocator: std.mem.Allocator, bound: []const u8) ![]const u8 {
    for (bound) |c| {
        if (c < '0' or c > '9') {
            return try std.fmt.allocPrint(allocator, "@as(usize, @intCast({s}))", .{bound});
        }
    }
    return bound;
}

fn splitRangeExpr(expr: []const u8) ?struct { lo: []const u8, hi: []const u8 } {
    const t = std.mem.trim(u8, expr, " \t\n\r");
    var depth: usize = 0;
    var i: usize = 0;
    while (i + 1 < t.len) : (i += 1) {
        switch (t[i]) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => depth -|= 1,
            '.' => {
                if (depth == 0 and t[i + 1] == '.' and (i == 0 or t[i - 1] != '.')) {
                    const lo = std.mem.trim(u8, t[0..i], " \t");
                    const hi = std.mem.trim(u8, t[i + 2 ..], " \t");
                    if (lo.len == 0 or hi.len == 0) return null;
                    return .{ .lo = lo, .hi = hi };
                }
            },
            else => {},
        }
    }
    return null;
}

/// Render a `[template]` proc for one invocation, returning the rendered
/// inline_body (with the inline_stmt marker), or null if the invocation doesn't
/// resolve to a per-call template proc. Shared by top-level flows and nested
/// continuations so inline-template lowering works at every depth.
/// Monotonic per-process render counter backing the `__site` context key —
/// see its put site in renderTemplateInvocation.
var render_site_counter: usize = 0;

pub fn renderTemplateInvocation(
    all_items: []ast.Item,
    invocation: *const ast.Invocation,
    continuations: []const ast.Continuation,
    location: errors.SourceLocation,
    build_lang: []const u8,
    impl_event: ?*const ast.EventDecl,
    allocator: std.mem.Allocator,
) !?[]const u8 {
    // The per-call inline render happens UPSTREAM of the emitter's variant pick
    // (the template is spliced inline, not left as a surviving proc), so the
    // selection of `|zig` vs `|js` must happen HERE, keyed on the build language.
    // selectPerCallTemplateProc returns the `~[template]proc <name>|<build_lang>` proc,
    // or null if the invocation isn't a per-call template at all. A missing
    // lang variant for an event that DOES have a per-call template is a loud
    // compile error (never a silent fall-through to the `|zig` body on a JS
    // build — that is the leak this whole pass exists to kill).
    const proc = selectPerCallTemplateProc(allocator, all_items, &invocation.path, build_lang, location) orelse return null;

    // Build context from invocation args. Named args (`name: value`) key on the
    // arg name; positional args (`~for(&items)`, which parse with name == value)
    // bind to the event's field at that position so `{{ iterable }}` resolves.
    var ctx = liquid.Context.init(allocator);
    defer ctx.deinit();

    // `__site`: a render-unique token the template may splice into generated
    // names. Hosts that forbid local shadowing (C#: CS0136 fires on a nested
    // `for` redeclaring the outer's `__koru_item`) need every per-render
    // declaration spelled uniquely; hosts that allow it ignore the key. The
    // counter is file-scope and monotonic for the process — the walk order is
    // deterministic, so the numbering is too.
    render_site_counter += 1;
    try ctx.put("__site", .{ .string = try std.fmt.allocPrint(allocator, "{d}", .{render_site_counter}) });

    // `[parallel]` on the invocation — the parallel-scope marker (ruled in
    // frag-locksets-are-the-unit-of-synchronization). Templates see it as
    // `__parallel` ("parallel" or "") and may emit a chunk-split lowering.
    var parallel_text: []const u8 = "";
    for (invocation.annotations) |ann| {
        if (std.mem.eql(u8, ann, "parallel")) parallel_text = "parallel";
    }
    try ctx.put("__parallel", .{ .string = parallel_text });

    const event_decl = findEventDeclByLastSegment(allocator, all_items, &invocation.path);

    // The scrutinee of a `cond` (`~cond(expr)`) — the first arg's text. Threaded
    // to each arm's binder below: a cond arm reuses the payload-less terminal
    // marker, so the scrutinee it binds must be captured HERE, not by the
    // emitter's continue-marker resolver (which has no payload to bind).
    var scrutinee_text: []const u8 = "";

    for (invocation.args, 0..) |arg, i| {
        const raw_text = if (arg.expression_value) |expr_val| expr_val.text else arg.value;
        // PRESENCE (400_146, ruled 2026-07-03): inside the declaring event's
        // impl, an optional arm's bare name as `if`'s condition is a presence
        // test. The `~if` template bakes its condition right here ({{ expr }}),
        // upstream of every emitter rewrite site, so the substitution must happen
        // BEFORE the render — which is also why the BUILD LANGUAGE has to be
        // known here: the test is host text (`@hasDecl(__H, …)` vs
        // `H.… !== undefined`), and no later pass gets a chance to retarget it.
        // A required arm is left verbatim: the shape checker walls it (KORU131)
        // before emission is reached.
        const presence_text = try presenceRewriteTemplateArg(allocator, invocation, impl_event, raw_text, HostLang.of(build_lang));
        // The Zig spelling of the operators this host does not share: `~if(cmd
        // == "start")` bakes its condition right here, so the rewrites must be
        // applied before the render — same reasoning as the presence rewrite
        // above. JS keeps the verbatim text: its `==` already IS string value
        // equality and its `%` the same truncated remainder. Identity for
        // everything the rewriter doesn't recognize.
        const text = if (HostLang.of(build_lang) == .zig)
            (codegen_utils.rewriteZigExpr(allocator, presence_text) catch null) orelse presence_text
        else
            presence_text;
        if (i == 0) scrutinee_text = text;
        // resolveArgParamName: a bare pun names its field even when a desugar
        // appended it late; index is the fallback only for a name that is no field.
        const key = if (event_decl) |ed|
            ast.resolveArgParamName(arg, i, ed.input.fields)
        else
            arg.name;
        if (key.len > 0) {
            try ctx.put(key, .{ .string = text });
        }
    }

    // `__range_lo`/`__range_hi`: a bare `lo..hi` iterable splits by
    // arithmetic instead of materializing — a fold over N items can't
    // afford an N-deep buffer. Empty strings for any other expr shape.
    var par_lo: []const u8 = "";
    var par_hi: []const u8 = "";
    if (ctx.get("expr")) |v| {
        if (v == .string) {
            if (splitRangeExpr(v.string)) |r| {
                // Host-rule absorption: a Zig for-range demands usize bounds,
                // so a runtime (non-literal) bound is wrapped here — the
                // caller's i64 works bare. Integer literals coerce to usize
                // at comptime and stay literal (320_021 zero-overhead pin).
                par_lo = try rangeBoundForZig(allocator, r.lo);
                par_hi = try rangeBoundForZig(allocator, r.hi);
            }
        }
    }
    try ctx.put("__range_lo", .{ .string = par_lo });
    try ctx.put("__range_hi", .{ .string = par_hi });

    // `__cells`: the capture cells this scope partitions — one entry per
    // `.assignment` target found under the effect arms, each carrying the
    // written fields with a per-field fold-legality flag. Workers fold a
    // private copy (written fields start at the additive identity, the rest
    // inherit the fork's value); the join combines written fields with `+=`.
    // A write that is not provably additive renders as a @compileError at
    // the site — partitioning without a combine law would silently produce
    // a wrong cell. Terminal arms are excluded: they run after the join and
    // write the real cell.
    {
        var par_cells = std.StringArrayHashMap(ParallelCellSpec).init(allocator);
        defer par_cells.deinit();
        if (parallel_text.len > 0) {
            for (continuations) |*cont| {
                if (cont.kind != .effect) continue;
                try collectParallelCells(allocator, cont, &par_cells, false);
            }
        }
        const arr = try allocator.alloc(*liquid.Context, par_cells.count());
        var cell_it = par_cells.iterator();
        var ci: usize = 0;
        while (cell_it.next()) |entry| {
            const c = try allocator.create(liquid.Context);
            c.* = liquid.Context.init(allocator);
            // `name`: the worker-local / cap-field name (the assignment's
            // post-rename target); `real`: the outer cell var.
            try c.put("name", .{ .string = entry.key_ptr.* });
            try c.put("real", .{ .string = entry.value_ptr.real });
            try c.put("fields", .{ .array = try entry.value_ptr.fields.toOwnedSlice(allocator) });
            arr[ci] = c;
            ci += 1;
        }
        try ctx.put("__cells", .{ .array = arr });
    }

    // `__env`: hoisted bindings the surviving each body still references
    // (`@hoisted-env:<name>` marks stamped by hoistInvariantLoopPrefix). The
    // worker fn cannot see the enclosing scope's consts — Zig's namespace
    // boundary — and cannot rebind them under their own names — the no-shadow
    // rule reaches across it — so the body text is retargeted to a fresh
    // worker-local name (`__koru_parenv_<n>`) the template declares inside
    // `run` from a passed-in environment. Without the marks the key is an
    // empty array. The retarget mutates the live AST, like the cell retarget
    // above — a [parallel] each body only ever emits inside `run`.
    {
        var env_names = try std.ArrayList(*liquid.Context).initCapacity(allocator, 0);
        if (parallel_text.len > 0) {
            for (invocation.marks) |m| {
                if (!std.mem.startsWith(u8, m, "@hoisted-env:")) continue;
                const name = m["@hoisted-env:".len..];
                const local = try std.fmt.allocPrint(allocator, "__koru_parenv_{s}", .{name});
                for (continuations) |*cont| {
                    if (cont.kind != .effect) continue;
                    try renameEnvRefs(allocator, cont, name, local);
                }
                const ec = try allocator.create(liquid.Context);
                ec.* = liquid.Context.init(allocator);
                try ec.put("name", .{ .string = name });
                try ec.put("local", .{ .string = local });
                try env_names.append(allocator, ec);
            }
        }
        try ctx.put("__env", .{ .array = env_names.items });
    }

    // `binds`: the whole dispatch's binder preamble, emitted once ahead of the
    // arms so every arm's `when` guard can be read in condition position. Empty
    // for a template whose arms bind nothing (`~if`, `~for`); `cond` is its
    // consumer. See buildCondBinds for why this is hoisted and deduped.
    //
    // ONE key, rendered in the BUILD language — not a `binds`/`binds_js` pair.
    // The two `[template]` cond variants share every structural decision
    // (which arms bind, dedup by name, hoisting ahead of the cascade); only the
    // declaration syntax differs, and that is what HostLang selects. A second
    // context key would have let the next person improve one host's binder and
    // silently leave the other behind — the two-lowerings-of-one-construct shape
    // `~for`/`scan` was converged to avoid (control.kz, `~for` prose).
    try ctx.put("binds", .{ .string = try buildCondBinds(allocator, continuations, scrutinee_text, HostLang.of(build_lang)) });

    // Expose the invoking handlers to the template, SPLIT BY KIND. Effect
    // handlers (`! each`, fire 0-to-N during) land under `effects["<branch>"]`;
    // terminal handlers (`| done`, fire once after) under
    // `continuations["<branch>"]`. The pair is complete — there is no third
    // branch-kind — so this exhausts the surface. Each entry is a sub-context
    // { link, binding, guard, kind, inlined_link }; presence doubles as
    // truthiness. See the template-engine cluster (250_*) for what templates
    // program against. This is a pure SEMANTIC split — the AST keeps one
    // `Continuation` type carrying `kind`; only the template-facing names differ.
    {
        var by_effect = std.StringHashMap(std.ArrayList(*liquid.Context)).init(allocator);
        var by_terminal = std.StringHashMap(std.ArrayList(*liquid.Context)).init(allocator);
        for (continuations, 0..) |cont, idx| {
            if (cont.branch.len == 0) continue; // skip void-chain continuations
            const sub = try allocator.create(liquid.Context);
            sub.* = liquid.Context.init(allocator);
            try sub.put("link", .{ .string = cont.branch });
            try sub.put("binding", .{ .string = cont.binding orelse "" });
            // A `cond` arm's `when` guard is baked into the cascade by the
            // template render, so the Zig operator spelling applies here — the
            // emitter's guard sites never see this text.
            const guard_text: []const u8 = blk: {
                const g = cont.condition orelse break :blk "";
                if (HostLang.of(build_lang) != .zig) break :blk g;
                break :blk (codegen_utils.rewriteZigExpr(allocator, g) catch null) orelse g;
            };
            try sub.put("guard", .{ .string = guard_text });
            try sub.put("kind", .{ .string = if (cont.kind == .effect) "effect" else "terminal" });
            // `inlined_link` is a marker the emitter resolves to the handler's
            // body spliced INLINE (in the enclosing scope), vs `link` which is a
            // call to the isolated Handlers fn. `<idx>` is this continuation's
            // position in the node's continuation list — the same slice the
            // emitter resolves against, so it round-trips deterministically.
            const marker = try std.fmt.allocPrint(allocator, "__koru_inline_{d}", .{idx});
            try sub.put("inlined_link", .{ .string = marker });
            // `inlined_link[scope]` splices the body identically AND declares the
            // handler an obligation boundary: the `scoped_` infix is a signal the
            // template_processor scans for post-render to stamp `@scope` on this
            // continuation. Scope is thus a property of the SPLICE SITE the
            // template author chooses, not of the event declaration. Stored under
            // the literal key — liquid's dotted access is exact-match, so
            // `{{ h.inlined_link[scope] }}` resolves here with no parser change.
            const scoped_marker = try std.fmt.allocPrint(allocator, "__koru_inline_scoped_{d}", .{idx});
            try sub.put("inlined_link[scope]", .{ .string = scoped_marker });
            // `continue`: a continuation is CONTINUED (continuation-passing —
            // the producer hands off to the consumer's handler), not called. For
            // terminal handlers, expose a `__koru_continue_<idx>` marker the
            // emitter resolves to the consumer's terminal body at the hand-off
            // point. Effects never get this — they fire during and are called.
            // This is the continuation half of the effect/continuation symmetry
            // (`effects[..]` → call; `continuations[..]` → continue). NB: `.continue`
            // names the concept; the Zig lowering happens to be `return`, but that
            // is a backend detail this surface deliberately does not leak.
            if (cont.kind != .effect) {
                const cont_marker = try std.fmt.allocPrint(allocator, "__koru_continue_{d}", .{idx});
                try sub.put("continue", .{ .string = cont_marker });
                // `continue[unguarded]` hands off the SAME body without the
                // `if (<guard>)` wrapper the plain marker carries — for a
                // template that has already put the guard somewhere the plain
                // marker cannot reach. `cond` needs exactly this: its guards go
                // into an `if / else if` cascade's condition position, and a
                // second copy inside the body would evaluate every guard twice.
                // Which of the two a hand-off uses is a property of the SPLICE
                // SITE the template author chooses, same as `inlined_link[scope]`.
                const bare_marker = try std.fmt.allocPrint(allocator, "__koru_continue_bare_{d}", .{idx});
                try sub.put("continue[unguarded]", .{ .string = bare_marker });
            }

            const target_map = if (cont.kind == .effect) &by_effect else &by_terminal;
            const gop = try target_map.getOrPut(cont.branch);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(allocator, sub);
        }

        const Putter = struct {
            fn flush(c: *liquid.Context, map: *std.StringHashMap(std.ArrayList(*liquid.Context)), comptime prefix: []const u8, a: std.mem.Allocator) !void {
                var it = map.iterator();
                while (it.next()) |entry| {
                    const arr = try a.alloc(*liquid.Context, entry.value_ptr.items.len);
                    @memcpy(arr, entry.value_ptr.items);
                    const key = try std.fmt.allocPrint(a, prefix ++ "[\"{s}\"]", .{entry.key_ptr.*});
                    try c.put(key, .{ .array = arr });
                }
            }
        };
        try Putter.flush(&ctx, &by_effect, "effects", allocator);
        try Putter.flush(&ctx, &by_terminal, "continuations", allocator);

        // Direct `continuations["<branch>"].continue` keys, so a template writes
        // `{{ continuations["done"].continue }}` WITHOUT iterating — a continuation
        // is continued once, not called N times. Stored under the literal dotted
        // key (liquid's access is exact-match, no parser change). Concatenates
        // markers if a branch carries multiple handlers (when-guards).
        {
            var it = by_terminal.iterator();
            while (it.next()) |entry| {
                var buf: std.ArrayList(u8) = .empty;
                for (entry.value_ptr.items) |sub| {
                    if (sub.get("continue")) |v| {
                        if (v == .string) try buf.appendSlice(allocator, v.string);
                    }
                }
                const key = try std.fmt.allocPrint(allocator, "continuations[\"{s}\"].continue", .{entry.key_ptr.*});
                try ctx.put(key, .{ .string = try buf.toOwnedSlice(allocator) });
            }
        }
    }

    // Per-call templates can call filters (e.g. `parse_range` for cross-target
    // `~for`). Build the registry and render through it.
    var filters = liquid.FilterRegistry.init(allocator);
    defer filters.deinit();
    try filters.put("parse_range", parseRangeFilter);
    try filters.put("parse_array", parseArrayFilter);
    try filters.put("js_lower", jsLowerFilter);
    try filters.put("cs_lower", csLowerFilter);
    try filters.put("c_lower", cLowerFilter);
    try filters.put("parse_fields", parseFieldsFilter);
    try filters.put("table_from", tableFromFilter);
    try filters.put("table_gaps", tableGapsFilter);
    try filters.put("table_type", tableTypeFilter);

    var comp_err: ?[]const u8 = null;
    field_list_diag = null;
    lower_diag = null;
    const rendered = liquid.renderWithEnv(allocator, proc.body.text, &ctx, &comp_err, .{ .filters = &filters }) catch |err| {
        if (err == error.CompError) {
            emitCompErrorAndExit(location, comp_err orelse "template comp error");
        }
        if (err == error.InvalidIfCondition) {
            emitInvalidConditionAndExit(location, comp_err orelse "");
        }
        // A parse filter's refusal (e.g. `parse_fields` on a malformed
        // `const { … }` block) carries its described message in the stash —
        // same emit-then-exit shape as the comp-error path above.
        if (field_list_diag) |msg| {
            emitMalformedFieldListAndExit(location, msg);
        }
        // A lower filter's refusal names the builtin in the stash — surface
        // it as a located diagnostic before the error falls any further.
        if (lower_diag) |ld| {
            emitUnsupportedBuiltinAndExit(location, ld.name, ld.lang);
        }
        return err;
    };

    // Prepend the `inline_stmt` marker so the emitter knows the rendered body is
    // statement-shaped (no trailing `;`). NOTE: we do NOT blank `proc.body` —
    // the emitter stubs `[template]` handlers (`unreachable`), and blanking
    // would corrupt rendering for any *second* invocation of the same template.
    const inline_marker = "//@koru:inline_stmt\n";
    return try std.fmt.allocPrint(allocator, "{s}{s}", .{ inline_marker, rendered });
}

fn maybeRenderPerCall(
    all_items: []ast.Item,
    flow: *ast.Flow,
    build_lang: []const u8,
    allocator: std.mem.Allocator,
) !void {
    // The event this flow implements (`gen = for(...)`, `query = if(...)`),
    // if any — presence expressions resolve against ITS optional arms.
    const impl_event: ?*const ast.EventDecl = blk: {
        const impl_path = flow.impl_of orelse break :blk null;
        break :blk findEventDeclByLastSegment(allocator, all_items, &impl_path);
    };
    // `[parallel]<name> = <head call>`: the impl decl's annotation marks the
    // head call — the hint text's own contract ("the impl carries the
    // annotation and the head call it names supplies the open vocabulary").
    // Graft it onto the head invocation's annotation set so `__parallel` sees
    // it; without this the decl spelling parsed, seeded the flood, and
    // silently did nothing.
    if (flow.inline_body == null) {
        var impl_parallel = false;
        for (flow.annotations) |ann| {
            if (std.mem.eql(u8, ann, "parallel")) impl_parallel = true;
        }
        if (impl_parallel) {
            const head_inv = flow.invMut();
            var head_has = false;
            for (head_inv.annotations) |ann| {
                if (std.mem.eql(u8, ann, "parallel")) head_has = true;
            }
            if (!head_has) {
                const grown = try allocator.alloc([]const u8, head_inv.annotations.len + 1);
                @memcpy(grown[0..head_inv.annotations.len], head_inv.annotations);
                grown[head_inv.annotations.len] = try allocator.dupe(u8, "parallel");
                head_inv.annotations = grown;
            }
        }
        if (try renderTemplateInvocation(all_items, flow.inv(), flow.body.continuations, flow.location, build_lang, impl_event, allocator)) |rendered| {
            flow.inline_body = rendered;
            log.debug("[TEMPLATE/per-call] rendered '{s}' at top-level call site\n", .{
                if (flow.inv().path.segments.len > 0) flow.inv().path.segments[0] else "<?>",
            });
        }
    }

    // If the rendered body spliced any handler with `[scope]`, stamp `@scope` on
    // the matching continuations so the obligation checker treats each handler
    // body as a per-iteration scope boundary (auto-discharge per loop).
    if (flow.inline_body) |body| {
        try tagScopeFromRenderedBody(body, @constCast(flow.body.continuations), allocator);
    }

    // Nested template invocations (e.g. `~for` inside a pipeline continuation)
    // get the same per-call rendering, depth-first. The inline_body lands on
    // the continuation's invocation node; emitContinuationBody honors it via the
    // shared emitInlineBodyNode — the SAME path as a top-level flow.
    try renderNestedTemplates(all_items, @constCast(flow.body.continuations), build_lang, impl_event, allocator);
}

/// Scope is declared at the SPLICE SITE, not the event. When a template splices
/// a handler with `{{ h.inlined_link[scope] }}`, that renders a
/// `__koru_inline_scoped_<idx>` marker into the body. After rendering, scan the
/// body for those markers and stamp `@scope` onto the matching continuations'
/// `binding_annotations`. The obligation checker (`auto_discharge_inserter`)
/// reads `@scope` on a continuation and treats that handler body as a scope
/// boundary — per-iteration resource discharge, outer resources suspended. This
/// is how a template construct declares "this spliced body is a scope" without a
/// dedicated node and without baking scope into the event declaration: the
/// template author picks `inlined_link[scope]` exactly where the boundary is.
const SCOPED_SPLICE_MARKER = "__koru_inline_scoped_";

fn tagScopeFromRenderedBody(
    rendered: []const u8,
    continuations: []ast.Continuation,
    allocator: std.mem.Allocator,
) !void {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, rendered, pos, SCOPED_SPLICE_MARKER)) |m| {
        var i = m + SCOPED_SPLICE_MARKER.len;
        if (codegen_utils.scanDecimalIndex(rendered, &i)) |idx| {
            if (idx < continuations.len) {
                try stampScope(&continuations[idx], allocator);
            }
        }
        pos = i;
    }
}

/// Idempotently add `@scope` to a continuation's `binding_marks`.
fn stampScope(cont: *ast.Continuation, allocator: std.mem.Allocator) !void {
    for (cont.binding_marks) |mark| {
        if (std.mem.eql(u8, mark, "@scope")) return;
    }
    const old = cont.binding_marks;
    const new_marks = try allocator.alloc([]const u8, old.len + 1);
    @memcpy(new_marks[0..old.len], old);
    new_marks[old.len] = "@scope";
    cont.binding_marks = new_marks;
}

/// Walk continuations depth-first, rendering any `for`/template invocation found
/// as a continuation's node. This is what makes nested `~for` (`| result r |>
/// for(0..r) ! each … | done …`) lower the same as a top-level `~for`.
fn renderNestedTemplates(
    all_items: []ast.Item,
    continuations: []ast.Continuation,
    build_lang: []const u8,
    impl_event: ?*const ast.EventDecl,
    allocator: std.mem.Allocator,
) !void {
    for (continuations) |*cont| {
        if (cont.node) |*node| {
            if (node.* == .invocation) {
                if (node.invocation.inline_body == null) {
                    if (try renderTemplateInvocation(all_items, &node.invocation, cont.continuations, .{ .file = "generated", .line = 0, .column = 0 }, build_lang, impl_event, allocator)) |rendered| {
                        node.invocation.inline_body = rendered;
                        log.debug("[TEMPLATE/per-call] rendered nested '{s}'\n", .{
                            if (node.invocation.path.segments.len > 0) node.invocation.path.segments[0] else "<?>",
                        });
                    }
                }
                // Same splice-driven `@scope` stamping for nested constructs.
                if (node.invocation.inline_body) |body| {
                    try tagScopeFromRenderedBody(body, @constCast(cont.continuations), allocator);
                }
            }
        }
        try renderNestedTemplates(all_items, @constCast(cont.continuations), build_lang, impl_event, allocator);
    }
}

/// PRESENCE substitution for a template-invocation arg: `if(<optional arm>)`
/// inside the arm's declaring event's impl becomes a host presence test.
/// Only the `if` keyword event's condition is a presence home (ruled
/// 2026-07-03 — the other home, `when` guards, is emitter-resolved because
/// guards are not baked by templates). Anything that isn't a bare optional-arm
/// name of the enclosing impl event passes through verbatim.
///
/// The test is HOST text, so it is keyed on the build language — this render sits
/// upstream of every emitter rewrite site (the `~if` template bakes its condition
/// right here), which is exactly why the language has to be known at this point.
///
///   zig   `@hasDecl(__H, "arm")`   the handler TYPE param; a comptime bool, so
///                                  Zig analyzes only the taken branch and the
///                                  absent case never names `__H.arm`.
///   js    `H.arm !== undefined`    `H` is the JS twin of `__H` (js_emitter.zig
///                                  :270-279 takes it on every effect-bearing
///                                  event and binds `const arm = H.arm;` for
///                                  each DECLARED branch, optional included, so
///                                  an absent arm reads `undefined` rather than
///                                  throwing). Asked of the handler bundle, not
///                                  of the derived local, so it stays true to
///                                  `@hasDecl`'s question and does not depend on
///                                  the alias line. JS has no comptime, so both
///                                  arms are emitted and the guard keeps the
///                                  absent one from ever being called.
fn presenceRewriteTemplateArg(
    allocator: std.mem.Allocator,
    invocation: *const ast.Invocation,
    impl_event: ?*const ast.EventDecl,
    text: []const u8,
    host: HostLang,
) ![]const u8 {
    const ev = impl_event orelse return text;
    if (invocation.path.segments.len == 0) return text;
    if (!std.mem.eql(u8, invocation.path.segments[invocation.path.segments.len - 1], "if")) return text;
    const trimmed = std.mem.trim(u8, text, " \t");
    for (ev.branches) |*b| {
        if (b.kind != .effect) continue;
        if (!b.is_optional) continue;
        if (!std.mem.eql(u8, b.name, trimmed)) continue;
        return switch (host) {
            .zig => try std.fmt.allocPrint(allocator, "@hasDecl(__H, \"{s}\")", .{b.name}),
            .js => try std.fmt.allocPrint(allocator, "H.{s} !== undefined", .{b.name}),
            .cs => try std.fmt.allocPrint(allocator, "H.{s} != null", .{b.name}),
        };
    }
    return text;
}

/// Per-epoch decl index for the two per-invocation lookups below. Both are
/// "first match wins" DFS scans over the same item tree — the per-call pass
/// asks them once per invocation site, so they used to cost
/// O(invocations × items). Epoch contract: the items slice header (ptr + len)
/// identifies the tree; any splice that changes decls reallocates the slice.
const DeclIndex = struct {
    /// last-segment name → first event decl in DFS order
    events: std.StringHashMapUnmanaged(*const ast.EventDecl) = .{},
    /// last-segment name → all [template] procs in DFS order
    tprocs: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(*ast.ProcDecl)) = .{},
};

var declidx_epoch_ptr: usize = 0;
var declidx_epoch_len: usize = std.math.maxInt(usize);
var declidx: ?DeclIndex = null;

fn buildDeclIndex(allocator: std.mem.Allocator, idx: *DeclIndex, items: []ast.Item) void {
    for (items) |*item| {
        switch (item.*) {
            .event_decl => |*ed| {
                if (ed.path.segments.len == 0) continue;
                const name = ed.path.segments[ed.path.segments.len - 1];
                if (!idx.events.contains(name))
                    idx.events.put(allocator, name, ed) catch unreachable;
            },
            .proc_decl => |*pd| {
                if (pd.path.segments.len == 0) continue;
                if (perCallTemplateLang(pd) == null) continue;
                const name = pd.path.segments[pd.path.segments.len - 1];
                const gop = idx.tprocs.getOrPut(allocator, name) catch unreachable;
                if (!gop.found_existing) gop.value_ptr.* = .{};
                gop.value_ptr.append(allocator, pd) catch unreachable;
            },
            .module_decl => |*md| buildDeclIndex(allocator, idx, @constCast(md.items)),
            else => {},
        }
    }
}

fn declIndex(allocator: std.mem.Allocator, items: []ast.Item) *const DeclIndex {
    if (declidx_epoch_ptr != @intFromPtr(items.ptr) or declidx_epoch_len != items.len) {
        var idx: DeclIndex = .{};
        buildDeclIndex(allocator, &idx, items);
        declidx = idx;
        declidx_epoch_ptr = @intFromPtr(items.ptr);
        declidx_epoch_len = items.len;
    }
    return &declidx.?;
}

/// Find the event declaration whose path's last segment matches the
/// invocation's last segment (top-level + nested modules). Used to bind
/// positional invocation args to the event's field names.
pub fn findEventDeclByLastSegment(allocator: std.mem.Allocator, items: []ast.Item, path: *const ast.DottedPath) ?*const ast.EventDecl {
    if (path.segments.len == 0) return null;
    return declIndex(allocator, items).events.get(path.segments[path.segments.len - 1]);
}

/// Is this proc a `[template]`? The declaration kind lives in the bracket —
/// never in the variant slot (ruling 2026-08-16).
fn isTemplateProc(proc: *const ast.ProcDecl) bool {
    for (proc.annotations) |ann| {
        if (std.mem.eql(u8, ann, TEMPLATE_ANNOTATION)) return true;
    }
    return false;
}

/// The build-language variant of a `[template]` proc, e.g. `zig` for
/// `~[template]proc for|zig` or `js` for `~[template]proc for|js`. Returns
/// null unless the proc is a template with an explicit `|lang` target (the
/// old variant-slot spelling required the lang segment too — that stays).
fn perCallTemplateLang(proc: *const ast.ProcDecl) ?[]const u8 {
    if (!isTemplateProc(proc)) return null;
    const target = proc.target orelse return null;
    const lang = parseTag(target[0..firstTagEnd(target)]).name;
    if (lang.len == 0) return null;
    return lang;
}
/// Surface a missing-target-variant as a fantastic, located Koru diagnostic
/// (KORU121), then fail the compile. This is the loud failure that replaces the
/// old silent `|zig`-body leak onto a non-Zig target: a per-call template
/// construct (`~for`, `~if`, …) was invoked on a `--lang=<build_lang>` build,
/// but the construct only declares `~[template]proc <event>|<other-lang>`.
fn emitMissingVariantAndExit(
    location: errors.SourceLocation,
    event_name: []const u8,
    build_lang: []const u8,
) noreturn {
    std.debug.print(
        \\error[{s}]: control-flow construct `~{s}` has no `[template] proc {s}` for the `--lang={s}` build
        \\  --> {s}:{d}:{d}
        \\  `~{s}` is a per-call template: its body is spliced inline at the call
        \\  site BEFORE the emitter picks a target, so the body must be chosen
        \\  here, by build language. This build is `{s}`, but `~[template]proc {s}|{s}` is not declared.
        \\  fix: add `~[template]proc {s}|{s} {{ ... }}` next to the existing
        \\  variants in the construct's source (e.g. koru_std/control.kz), emitting
        \\  a {s}-native body.
        \\
    , .{
        @tagName(errors.ErrorCode.KORU121),
        event_name,
        build_lang,
        build_lang,
        location.file,
        location.line,
        location.column,
        event_name,
        build_lang,
        event_name,
        build_lang,
        event_name,
        build_lang,
        build_lang,
    });
    std.process.exit(1);
}

/// Select the per-call template proc for an invocation, keyed on build language.
///
/// Per-call template selection happens UPSTREAM of the emitter's variant pick,
/// so it must be target-aware HERE — STRICT, with no cross-lang fallback. Walk
/// every proc whose path last-segment matches the invocation's, classify each
/// via `perCallTemplateLang`:
///   - If NONE are per-call templates → return null (ordinary invocation; the
///     caller leaves it untouched).
///   - If a per-call template variant matches `build_lang` exactly → return it.
///   - If per-call template variants exist but NONE match `build_lang` → loud
///     KORU121 (never fall back to `|zig` on a JS build).
fn selectPerCallTemplateProc(
    allocator: std.mem.Allocator,
    items: []ast.Item,
    path: *const ast.DottedPath,
    build_lang: []const u8,
    location: errors.SourceLocation,
) ?*ast.ProcDecl {
    if (path.segments.len == 0) return null;
    const target_name = path.segments[path.segments.len - 1];

    // Only [template] procs are indexed; the list's existence IS the
    // saw_any_template signal, and DFS order picks the first lang match —
    // the same answer the item-by-item walk gave.
    const list = declIndex(allocator, items).tprocs.get(target_name) orelse return null;
    for (list.items) |pd| {
        const lang = perCallTemplateLang(pd) orelse continue;
        if (std.mem.eql(u8, lang, build_lang)) return pd;
    }

    // A per-call template construct exists for this event name, but no variant
    // matches the build language — fail loudly rather than leak a wrong-target
    // body.
    emitMissingVariantAndExit(location, target_name, build_lang);
}

/// Find the end of the first tag in a variant chain, respecting `(...)`
/// argument groups. For `template(once)|zig`, returns index of the `|`
/// between `)` and `zig`. For `template|zig`, returns index of the first `|`.
fn firstTagEnd(target: []const u8) usize {
    var i: usize = 0;
    var paren_depth: usize = 0;
    while (i < target.len) : (i += 1) {
        const c = target[i];
        if (c == '(') paren_depth += 1 else if (c == ')') {
            if (paren_depth > 0) paren_depth -= 1;
        } else if (c == '|' and paren_depth == 0) {
            return i;
        }
    }
    return target.len;
}

/// Split `template(once)` into base name `template` and args `once` (or
/// empty if no args). Returns null base if the tag isn't a valid form.
const TagParts = struct {
    name: []const u8,
    args: []const u8, // empty if no `(...)` group
};

fn parseTag(tag: []const u8) TagParts {
    if (std.mem.indexOfScalar(u8, tag, '(')) |open| {
        // Expect closing paren at end.
        if (tag.len > 0 and tag[tag.len - 1] == ')') {
            return .{ .name = tag[0..open], .args = tag[open + 1 .. tag.len - 1] };
        }
    }
    return .{ .name = tag, .args = "" };
}

test "parse_array: inline literal → ctype + elems; other iterables stay non-array" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const Case = struct { in: []const u8, lit: bool, arr: bool, ct: []const u8, elems: []const u8 };
    const cases = [_]Case{
        .{ .in = "&[_]i32{ 3, 1, 4, 1, 5 }", .lit = true, .arr = true, .ct = "int32_t", .elems = "3, 1, 4, 1, 5" },
        .{ .in = "[_]u8{ 'a', 'b' }", .lit = true, .arr = true, .ct = "uint8_t", .elems = "'a', 'b'" },
        .{ .in = "&[4]i64{ 1, 2, 3, 4 }", .lit = true, .arr = true, .ct = "long long", .elems = "1, 2, 3, 4" },
        // Literal shape, element type outside the fragment → the named
        // refusal arm (is_array_literal true, is_array false).
        .{ .in = "&[_]Point{ p, q }", .lit = true, .arr = false, .ct = "", .elems = "p, q" },
        // Not literals at all — the __koru_len/__koru_idx marker arm.
        .{ .in = "xs", .lit = false, .arr = false, .ct = "", .elems = "" },
        .{ .in = "0..10", .lit = false, .arr = false, .ct = "", .elems = "" },
        .{ .in = "&xs", .lit = false, .arr = false, .ct = "", .elems = "" },
        .{ .in = "items[i]", .lit = false, .arr = false, .ct = "", .elems = "" },
        .{ .in = "&[_]i32{ 1 } + tail", .lit = false, .arr = false, .ct = "", .elems = "" },
    };

    for (cases) |c| {
        const v = try parseArrayFilter(a, &.{.{ .string = c.in }});
        try std.testing.expect(v == .record);
        try std.testing.expectEqual(c.lit, v.record.get("is_array_literal").?.boolean);
        try std.testing.expectEqual(c.arr, v.record.get("is_array").?.boolean);
        try std.testing.expectEqualStrings(c.ct, v.record.get("ctype").?.string);
        try std.testing.expectEqualStrings(c.elems, v.record.get("elems").?.string);
    }
}

test "parse_fields: splits brace-optional, comma/newline-separated field lists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const Case = struct { in: []const u8, names: []const []const u8, vals: []const []const u8, types: []const []const u8 };
    const cases = [_]Case{
        // Comma-separated; values returned VERBATIM (string literal keeps its quotes), no type annotation.
        .{ .in = "name: \"Claude\", count: 42", .names = &.{ "name", "count" }, .vals = &.{ "\"Claude\"", "42" }, .types = &.{ "", "" } },
        // Newline-separated — the canonical `const { … }` block shape.
        .{ .in = "name: \"Claude\"\n    count: 42\n", .names = &.{ "name", "count" }, .vals = &.{ "\"Claude\"", "42" }, .types = &.{ "", "" } },
        // Wrapping braces are accepted and stripped.
        .{ .in = "{ a: 1, b: 2 }", .names = &.{ "a", "b" }, .vals = &.{ "1", "2" }, .types = &.{ "", "" } },
        // A nested struct value's inner comma is NOT a field separator.
        .{ .in = "pt: Point{ x: 1, y: 2 }, n: 3", .names = &.{ "pt", "n" }, .vals = &.{ "Point{ x: 1, y: 2 }", "3" }, .types = &.{ "", "" } },
        // A comma inside a string literal is NOT a field separator.
        .{ .in = "s: \"a, b\"", .names = &.{"s"}, .vals = &.{"\"a, b\""}, .types = &.{""} },
        // Optional `[base_type]` annotation is peeled: value/type split per field.
        .{ .in = "x: 10[i32], y: 20", .names = &.{ "x", "y" }, .vals = &.{ "10", "20" }, .types = &.{ "i32", "" } },
        .{ .in = "ratio: 3.14[f64], flag: true[bool]", .names = &.{ "ratio", "flag" }, .vals = &.{ "3.14", "true" }, .types = &.{ "f64", "bool" } },
        // A leading-`[` array literal is NOT a type annotation (no value before `[`).
        .{ .in = "arr: [1, 2, 3]", .names = &.{"arr"}, .vals = &.{"[1, 2, 3]"}, .types = &.{""} },
        // A non-base-type trailing `[…]` is left in the value.
        .{ .in = "got: thing[99]", .names = &.{"got"}, .vals = &.{"thing[99]"}, .types = &.{""} },
    };

    for (cases) |c| {
        const v = try parseFieldsFilter(a, &.{.{ .string = c.in }});
        try std.testing.expect(v == .array);
        try std.testing.expectEqual(c.names.len, v.array.len);
        for (v.array, 0..) |node, i| {
            try std.testing.expectEqualStrings(c.names[i], node.get("name").?.string);
            try std.testing.expectEqualStrings(c.vals[i], node.get("value").?.string);
            try std.testing.expectEqualStrings(c.types[i], node.get("type").?.string);
        }
    }
}

test "parse_fields: empty / malformed inputs yield an empty field list" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "", "   ", "{}", "{ }" }) |s| {
        const v = try parseFieldsFilter(a, &.{.{ .string = s }});
        try std.testing.expect(v == .array);
        try std.testing.expectEqual(@as(usize, 0), v.array.len);
    }
}

// The two host-keyed renders (see `HostLang`) are the only places a per-call
// template emits text that must be SPELLED in the build language. Both are
// reachable end-to-end only through positions the JS emitter cannot yet emit
// (a `cond` dispatch and an optional-arm presence test both live in a SUBFLOW
// impl, which js_emitter refuses with NoJsProcBody), so the regression corpus
// cannot judge the JS side of either one yet. These pin the rendered text
// directly, which is the part that is mine to get right.

test "cond binds: the scalar binder is declared in the build language" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // `cond(k) | c v when …` — one guarded arm binding the scrutinee to `v`.
    const conts = [_]ast.Continuation{.{
        .branch = "c",
        .binding = "v",
        .condition = "v > 2",
        .node = null,
        .indent = 0,
        .continuations = &.{},
        .location = .{ .file = "t", .line = 3, .column = 1 },
    }};

    // Zig carries the `_ = &v;` unused-suppression it needs; JS must not, because
    // `_ = &v;` is not parseable there and an unused const is legal anyway.
    try std.testing.expectEqualStrings(
        "const v = k; _ = &v; ",
        try buildCondBinds(a, &conts, "k", .zig),
    );
    try std.testing.expectEqualStrings(
        "const v = k; ",
        try buildCondBinds(a, &conts, "k", .js),
    );
}

test "cond binds: a struct scrutinee lowers to each host's literal syntax" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // `cond({ value: n }) | c { value } when …` — destructure binder. The
    // scrutinee is materialized to a site-unique temp, then one const per leaf.
    const fields = [_]ast.DestructureField{.{ .name = "value", .path = "value" }};
    const conts = [_]ast.Continuation{.{
        .branch = "c",
        .binding = null,
        .destructure = &fields,
        .condition = "value == 4",
        .node = null,
        .indent = 0,
        .continuations = &.{},
        .location = .{ .file = "t", .line = 9, .column = 3 },
    }};

    // Zig: anon-struct `.{ .value = n, }`. JS: object literal `{ value: n, }`.
    try std.testing.expectEqualStrings(
        "const __koru_cond_s_9_3 = .{ .value = n, }; _ = &__koru_cond_s_9_3; " ++
            "const value = __koru_cond_s_9_3.value; _ = &value; ",
        try buildCondBinds(a, &conts, "{ value: n }", .zig),
    );
    try std.testing.expectEqualStrings(
        "const __koru_cond_s_9_3 = { value: n, }; " ++
            "const value = __koru_cond_s_9_3.value; ",
        try buildCondBinds(a, &conts, "{ value: n }", .js),
    );
}

test "cond binds: the binder that IS the scrutinee is never redeclared" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // `cond(k) | c k when …` (320_133's shape). `const k = k;` would self-shadow
    // on BOTH hosts — Zig rejects it, JS throws a TDZ ReferenceError — so the
    // binder is a no-op and the preamble stays empty either way.
    const conts = [_]ast.Continuation{.{
        .branch = "c",
        .binding = "k",
        .condition = "k == 1",
        .node = null,
        .indent = 0,
        .continuations = &.{},
        .location = .{ .file = "t", .line = 1, .column = 1 },
    }};
    try std.testing.expectEqualStrings("", try buildCondBinds(a, &conts, "k", .zig));
    try std.testing.expectEqualStrings("", try buildCondBinds(a, &conts, "k", .js));
}

test "presence: an optional arm's name becomes each host's presence test" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // `query = if(ask)` where query declares `! ?ask` (400_146's shape).
    const empty_shape = ast.Shape{ .fields = &.{} };
    const branches = [_]ast.Branch{
        .{ .name = "ask", .payload = empty_shape, .kind = .effect, .is_optional = true },
        .{ .name = "done", .payload = empty_shape, .kind = .terminal },
    };
    const ev = ast.EventDecl{
        .path = .{ .segments = &.{"query"} },
        .input = empty_shape,
        .branches = &branches,
    };
    const inv = ast.Invocation{ .path = .{ .segments = &.{"if"} }, .args = &.{} };

    // Zig asks the handler TYPE param; JS asks the handler OBJECT (js_emitter
    // :270 takes it as `H` on every effect-bearing event).
    try std.testing.expectEqualStrings(
        "@hasDecl(__H, \"ask\")",
        try presenceRewriteTemplateArg(a, &inv, &ev, "ask", .zig),
    );
    try std.testing.expectEqualStrings(
        "H.ask !== undefined",
        try presenceRewriteTemplateArg(a, &inv, &ev, "ask", .js),
    );

    // A REQUIRED arm is not a presence home — the shape checker walls it
    // (KORU131) — so it passes through verbatim on both hosts. Same for a name
    // that is no arm at all, and for any construct other than `if`.
    const other = ast.Invocation{ .path = .{ .segments = &.{"cond"} }, .args = &.{} };
    for ([_]HostLang{ .zig, .js }) |h| {
        try std.testing.expectEqualStrings("done", try presenceRewriteTemplateArg(a, &inv, &ev, "done", h));
        try std.testing.expectEqualStrings("nope", try presenceRewriteTemplateArg(a, &inv, &ev, "nope", h));
        try std.testing.expectEqualStrings("ask", try presenceRewriteTemplateArg(a, &other, &ev, "ask", h));
    }
}

// renameEnvRefs retargets every expression text under a continuation
// (condition, invocation/label args, assignment field exprs, conditional
// guards). Each text has a parse cache describing the ORIGINAL spelling —
// the pass must null it in the same breath (the comptime_eval.zig
// convention) or collapse-recursion keeps reading a parse of text that no
// longer exists.
test "renameEnvRefs nulls parse caches on retargeted text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const mkExpr = struct {
        fn f(a: std.mem.Allocator) !*ast.Expression {
            const e = try a.create(ast.Expression);
            e.* = .{ .node = .{ .identifier = "x" } };
            return e;
        }
    }.f;

    const mkCont = struct {
        fn f(
            a: std.mem.Allocator,
            node: ?ast.Node,
            continuations: []const ast.Continuation,
        ) !ast.Continuation {
            return .{
                .branch = try a.dupe(u8, ""),
                .binding = null,
                .condition = null,
                .node = node,
                .indent = 0,
                .continuations = continuations,
            };
        }
    }.f;

    // c1: plain invocation arg.
    const inv_args = try allocator.alloc(ast.Arg, 1);
    inv_args[0] = .{
        .name = try allocator.dupe(u8, "a"),
        .value = try allocator.dupe(u8, "x + 1"),
        .parsed_expression = try mkExpr(allocator),
    };
    const c1 = try mkCont(allocator, .{ .invocation = .{
        .path = .{ .segments = &.{"step"} },
        .args = inv_args,
    } }, &.{});

    // c2: label_with_invocation arg.
    const lwi_args = try allocator.alloc(ast.Arg, 1);
    lwi_args[0] = .{
        .name = try allocator.dupe(u8, "b"),
        .value = try allocator.dupe(u8, "x * 2"),
        .parsed_expression = try mkExpr(allocator),
    };
    const c2 = try mkCont(allocator, .{ .label_with_invocation = .{
        .label = try allocator.dupe(u8, "lbl"),
        .invocation = .{
            .path = .{ .segments = &.{"step"} },
            .args = lwi_args,
        },
    } }, &.{});

    // c3: assignment field expression.
    const asgn_fields = try allocator.alloc(ast.Field, 1);
    asgn_fields[0] = .{
        .name = try allocator.dupe(u8, "f"),
        .type = try allocator.dupe(u8, "i64"),
        .expression_str = try allocator.dupe(u8, "x * 3"),
        .expression = try mkExpr(allocator),
        .owns_expression = true,
    };
    const c3 = try mkCont(allocator, .{ .assignment = .{
        .target = try allocator.dupe(u8, "cell"),
        .fields = asgn_fields,
    } }, &.{});

    // c4: conditional node — guard text + nested branch body arg.
    const inner_args = try allocator.alloc(ast.Arg, 1);
    inner_args[0] = .{
        .name = try allocator.dupe(u8, "c"),
        .value = try allocator.dupe(u8, "x - 1"),
        .parsed_expression = try mkExpr(allocator),
    };
    const inner = try mkCont(allocator, .{ .invocation = .{
        .path = .{ .segments = &.{"inner"} },
        .args = inner_args,
    } }, &.{});
    const branch_body = try allocator.alloc(ast.Continuation, 1);
    branch_body[0] = inner;
    const branches = try allocator.alloc(ast.NamedBranch, 1);
    branches[0] = .{
        .name = try allocator.dupe(u8, "then"),
        .body = branch_body,
    };
    const c4 = try mkCont(allocator, .{ .conditional = .{
        .condition = try allocator.dupe(u8, "x == 1"),
        .condition_expr = try mkExpr(allocator),
        .branches = branches,
    } }, &.{});

    const children = try allocator.alloc(ast.Continuation, 4);
    children[0] = c1;
    children[1] = c2;
    children[2] = c3;
    children[3] = c4;
    var root = try mkCont(allocator, null, children);
    root.condition = try allocator.dupe(u8, "x > 0");
    root.condition_expr = try mkExpr(allocator);

    try renameEnvRefs(allocator, &root, "x", "y");

    // Every retargeted text lost its parse cache.
    try std.testing.expectEqualStrings("y > 0", root.condition.?);
    try std.testing.expect(root.condition_expr == null);

    const c1_arg = children[0].node.?.invocation.args[0];
    try std.testing.expectEqualStrings("y + 1", c1_arg.value);
    try std.testing.expect(c1_arg.parsed_expression == null);

    const c2_arg = children[1].node.?.label_with_invocation.invocation.args[0];
    try std.testing.expectEqualStrings("y * 2", c2_arg.value);
    try std.testing.expect(c2_arg.parsed_expression == null);

    const c3_field = children[2].node.?.assignment.fields[0];
    try std.testing.expectEqualStrings("y * 3", c3_field.expression_str.?);
    try std.testing.expect(c3_field.expression == null);

    const c4_node = &children[3].node.?;
    try std.testing.expectEqualStrings("y == 1", c4_node.conditional.condition);
    try std.testing.expect(c4_node.conditional.condition_expr == null);
    const inner_arg = c4_node.conditional.branches[0].body[0].node.?.invocation.args[0];
    try std.testing.expectEqualStrings("y - 1", inner_arg.value);
    try std.testing.expect(inner_arg.parsed_expression == null);
}
