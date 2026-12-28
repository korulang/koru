const std = @import("std");
const ast = @import("ast");
const ast_mangle = @import("ast_mangle");
const lexer = @import("lexer");
const errors = @import("errors");
const type_registry = @import("type_registry");
const expression_parser = @import("expression_parser");
const struct_literal = @import("struct_literal");
const annotation_parser = @import("annotation_parser");
const comptime_eval = @import("comptime_eval");
const ModuleResolver = @import("module_resolver").ModuleResolver;
const module_resolver_mod = @import("module_resolver");
const file_types = @import("file_types");

// Re-export ExpressionParser for runtime use (e.g., interpreter ~if)
pub const ExpressionParser = expression_parser.ExpressionParser;

// Debug logging disabled by default - set to true for verbose parser debugging
const DEBUG = false;
fn log_debug(comptime fmt: []const u8, args: anytype) void {
    if (DEBUG) std.debug.print(fmt, args);
}

/// A file-source closure (`<type>"path"` or `@"path"`) — a named struct so
/// both construction sites share one type.
const FileSourceMarker = struct { marker_idx: usize, typed: bool };

/// Attempt to parse an arg's value as an expression and store the result.
/// Values that don't parse (types, source blocks, module paths, partial matches) silently remain null.
pub fn tryParseArgExpression(allocator: std.mem.Allocator, arg: *ast.Arg) void {
    const trimmed = std.mem.trim(u8, arg.value, " \t");
    // Skip source blocks — not expressions
    if (trimmed.len >= 1 and trimmed[0] == '{') return;
    // Skip empty values
    if (trimmed.len == 0) return;

    var expr_parser = expression_parser.ExpressionParser.init(allocator, arg.value);
    defer expr_parser.deinit();

    if (expr_parser.parse()) |expr| {
        // Verify parser consumed ALL input (avoid partial matches like "i32" → "i" + leftover "32")
        const remaining = std.mem.trim(u8, expr_parser.input[expr_parser.pos..], " \t");
        if (remaining.len == 0) {
            arg.parsed_expression = expr;
        } else {
            // Partial parse — not a valid expression, free it
            var mutable_expr = @constCast(expr);
            mutable_expr.deinit(allocator);
        }
    } else |_| {}
}

/// Check if line has a source block pattern: `eventName { ... }` or `eventName(args) { ... }`
/// Source blocks are opaque - their content should not affect parsing decisions.
/// Returns true if there's a `{` that's NOT inside parentheses AND no `=` before it.
/// The `=` check distinguishes source blocks from subflow impls with branch constructors:
/// Net paren balance of a line, QUOTE-AWARE: parens inside string ("...") or
/// Net open-minus-close count for the `open`/`close` delimiter pair.
/// Quote-aware: characters inside string ('...' and "...") and
/// char ('...') literals are text, not structure. Backslash escapes honored.
/// A quote-blind count mistakes `if(c == '(')` for an unbalanced line — the
/// multiline joiner then swallows following branch lines (pinned by 210_122).
fn netDepth(s: []const u8, open: u8, close: u8) i32 {
    var depth: i32 = 0;
    var quote: u8 = 0; // 0 = not in a literal; otherwise the delimiter
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (quote != 0) {
            if (c == '\\') {
                i += 1; // skip the escaped char
            } else if (c == quote) {
                quote = 0;
            }
            continue;
        }
        if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == open) {
            depth += 1;
        } else if (c == close) {
            depth -= 1;
        }
    }
    return depth;
}

fn netParens(s: []const u8) i32 {
    return netDepth(s, '(', ')');
}

/// Index of the first `|>` at paren/brace depth 0 outside string literals,
/// or null — the "is there an inline chain, and where does the head end"
/// scan shared by the file-source, multi-line-block, and body-line paths.
fn findTopLevelPipeArrow(s: []const u8) ?usize {
    var i: usize = 0;
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;
    while (i + 1 < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;
        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{') brace_depth += 1;
        if (c == '}') brace_depth -= 1;
        if (paren_depth == 0 and brace_depth == 0 and c == '|' and s[i + 1] == '>') {
            return i;
        }
    }
    return null;
}

/// Index where `depth` returns to 0, or null if the text never closes it —
/// `//` comments end the scan and string/char literals don't count. `depth`
/// is updated in place so callers tracking a multi-line span keep their
/// running count.
fn indexOfBraceClose(text: []const u8, depth: *i32) ?usize {
    var in_string = false;
    var string_char: ?u8 = null;
    for (text, 0..) |c, idx| {
        // Skip line comments
        if (!in_string and c == '/' and idx + 1 < text.len and text[idx + 1] == '/') {
            break;
        }

        // Handle string literals
        if (!in_string and (c == '"' or c == '\'')) {
            in_string = true;
            string_char = c;
        } else if (in_string) {
            if (c == '\\' and idx + 1 < text.len) {
                continue; // Escaped char handled by next iteration
            } else if (c == string_char) {
                in_string = false;
                string_char = null;
            }
        } else {
            // Not in string or comment - count braces
            if (c == '{') depth.* += 1;
            if (c == '}') {
                depth.* -= 1;
                if (depth.* == 0) {
                    return idx;
                }
            }
        }
    }
    return null;
}

/// Net brace depth of a line, quote-aware (braces inside string/char
/// literals are text, not structure — the paren twin of `netParens`).
/// The multi-line source-block gatherer uses this to know WHEN a block
/// actually closes: an indent-only heuristic swallowed a following branch
/// line whenever an inline block closed mid-line (`} |> self { … }`),
/// silently discarding that branch's header (pinned by 210_139).
fn netBraces(s: []const u8) i32 {
    return netDepth(s, '{', '}');
}

/// A `.kmd` fenced code block's marker — the run that opened it.
const KmdFence = struct { char: u8, len: usize };

/// ``` or ~~~ run of >=3 at up to 3 spaces indent opens a fenced code
/// block (CommonMark). Returns the marker for close-matching, or null.
/// Runs before the `~`-sigil test in the `.kmd` classifier, which is what
/// makes `~~~` a tilde-fence rather than a malformed switch.
fn kmdFenceOpen(line: []const u8) ?KmdFence {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') : (i += 1) {}
    if (i > 3 or i >= line.len) return null;
    const ch = line[i];
    if (ch != '`' and ch != '~') return null;
    var run: usize = 0;
    while (i < line.len and line[i] == ch) : (i += 1) run += 1;
    if (run < 3) return null;
    return .{ .char = ch, .len = run };
}

/// A fence closes on a same-char run of at least the opener's length at
/// up to 3 spaces indent, followed by whitespace only (CommonMark).
fn kmdFenceClose(line: []const u8, fence: KmdFence) bool {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') : (i += 1) {}
    if (i > 3) return false;
    var run: usize = 0;
    while (i < line.len and line[i] == fence.char) : (i += 1) run += 1;
    if (run < fence.len) return false;
    while (i < line.len) : (i += 1) {
        if (line[i] != ' ' and line[i] != '\t') return false;
    }
    return true;
}

///   - Source block:   `~event { content }`      - no = before {
///   - Subflow impl:   `~event = branch { ... }` - has = before {
fn hasSourceBlock(s: []const u8) bool {
    var paren_depth: i32 = 0;
    var in_string = false;
    var seen_equals = false;
    var seen_arrow = false;

    for (s, 0..) |c, i| {
        // Track string state (skip escaped quotes)
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }

        if (in_string) continue;

        // Track paren depth
        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;

        // Track if we've seen = at top level (indicates subflow impl)
        if (c == '=' and paren_depth == 0) {
            seen_equals = true;
        }

        // Track if we've seen `->` at top level. A `{` after a top-level `->` is
        // the bare-return body (e.g. `~run -> { total: x*2 }`), not a source
        // block — let it fall through to the isBareReturnImpl dispatch.
        if (c == '-' and paren_depth == 0 and i + 1 < s.len and s[i + 1] == '>') {
            seen_arrow = true;
        }

        // A `{` at paren_depth 0, with no prior `=` or `->`, means source block
        if (c == '{' and paren_depth == 0) {
            return !seen_equals and !seen_arrow;
        }
    }

    return false;
}

/// Find '=' at the top level (not inside (), {}, or strings)
/// Used inside parseSubflowImpl to find the split point
fn findTopLevelEquals(s: []const u8) ?usize {
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;

    for (s, 0..) |c, i| {
        // Track string state (skip escaped quotes)
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }

        if (in_string) continue;

        // Track nesting depth
        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{') brace_depth += 1;
        if (c == '}') brace_depth -= 1;

        // Only match = at top level
        if (c == '=' and paren_depth == 0 and brace_depth == 0) {
            // Skip a `=` that is part of a multi-char operator, NOT the
            // impl/construct equals: `==`, `<=`, `>=`, `!=`. Without this a
            // comparison in a bare-produce body (`t -> a == b`, `t -> x <= y`)
            // was split at the `=` — the body read as an `=`-impl `t = a = b`,
            // minting a bogus flow named `= b` resolved as the dreaded
            // `unknown tor 'm:= b'` (pinned 110_032). `=>` must still match:
            // the caller's is_arrow check reads the `>` after it.
            const prev_is_cmp = i > 0 and (s[i - 1] == '=' or s[i - 1] == '<' or s[i - 1] == '>' or s[i - 1] == '!');
            const next_is_eq = i + 1 < s.len and s[i + 1] == '=';
            if (prev_is_cmp or next_is_eq) continue;
            return i;
        }
    }

    return null;
}

/// `-> name { field: value, … }` — a NAMED record produce, the twin of the
/// anonymous `-> { … }` beside it. Returns the brace index, or null.
///
/// Without this the produce reads as an INVOCATION, because `name { … }` is also
/// how you call something with a Source block and `looksLikeInvocation` is asked
/// first. A constructor was then parsed as a call to a tor nobody declared, and
/// the diagnostic said exactly that (`unknown tor 'x' in pipeline`) about a line
/// that constructs. A braced produce had therefore never worked on ANY event —
/// named single outcome or ordinary multi-branch alike.
///
/// The reading is safe to take here: measured across the whole corpus and
/// koru_std, `-> name {` occurs only as a comprehension row (`-> v{i}`, a
/// different construct in a different parse path) and inside raw MLIR text.
/// Nobody invokes with a Source block after `->`. The record check narrows it
/// further — free text in the braces is still a call.
fn namedRecordProduceBrace(text: []const u8) ?usize {
    if (text.len < 3) return null;
    if (text[text.len - 1] != '}') return null;
    const brace = std.mem.indexOfScalar(u8, text, '{') orelse return null;
    if (brace == 0) return null; // anonymous record produce — handled below
    const name = lexer.trim(text[0..brace]);
    if (name.len == 0) return null;
    if (!(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return null;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return null;
    }
    const braces = lexer.trim(text[brace..]);
    if (!struct_literal.isKoruStructLiteral(braces) and
        !struct_literal.isFieldPunningLiteral(braces)) return null;
    return brace;
}

/// Index of the first two-char operator at paren/brace depth 0 outside
/// string literals — `first` names the head character(s) (`"-"` for `->`,
/// `"="` for `=>`, `"-="` for either) and `second` the tail.
fn indexOfTopLevelOp(s: []const u8, first: []const u8, second: u8) ?usize {
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;
    var i: usize = 0;

    while (i + 1 < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;

        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{') brace_depth += 1;
        if (c == '}') brace_depth -= 1;

        if (paren_depth == 0 and brace_depth == 0 and
            std.mem.indexOfScalar(u8, first, c) != null and s[i + 1] == second)
        {
            return i;
        }
    }

    return null;
}

fn indexOfTopLevelArrow(s: []const u8) ?usize {
    return indexOfTopLevelOp(s, "-", '>');
}

fn hasTopLevelArrow(s: []const u8) bool {
    return indexOfTopLevelArrow(s) != null;
}

/// An unnamed `|>` step: no branch label, no guard — an invocation that
/// continues the chain rather than dispatching on it.
/// Mirrors `isUnnamedStep` in ast_transform.zig (kept local: it is not
/// exported and parser predates that file's import surface).
fn isChainStep(c: *const ast.Continuation) bool {
    if (c.branch.len != 0) return false;
    if (c.condition != null) return false;
    if (c.binding != null) return false;
    const node = c.node orelse return false;
    return node == .invocation;
}

/// Multi-line continuations attach to the deepest inline-chain tail — a
/// head built from `a |> b |> c` nests them under `c`; a head with no
/// chain takes them directly. An empty multi-line list leaves `cont`.
///
/// The collected list is not only arms: it interleaves named `|`/`!` arms
/// with further `|>` steps — an arm nested between two step lines dispatches
/// on the step directly above it. Walking it, each unnamed step nests under
/// the current tail and becomes the new tail (`|> a |> b` stays a chain),
/// while each named arm lands on the current tail. A flat dump under the
/// first tail stole later steps' arms — a `|> if`'s `| then` was claimed by
/// a preceding `|> if`, which reported both duplicate `then` (KORU028) and
/// an unhandled `if` (KORU022).
fn attachToDeepestChainTail(allocator: std.mem.Allocator, cont: *ast.Continuation, multi_line: []ast.Continuation) !void {
    if (multi_line.len == 0) return;
    // Ownership: every element is memcpy'd into a parent's `continuations`
    // below; the container slice itself is dead afterwards.
    defer allocator.free(multi_line);

    // Pass 1 — resolve each item's parent against the UNMUTATED tree, so no
    // pointer we hold can dangle under a later realloc. The stack is seeded
    // with the deepest inline-chain tail (`a |> b |> c` → `c`), bottomed at
    // `cont`. Seed-tail entries record the head line's indent, which is
    // shallower than every collected line, so only item-steps ever pop.
    var stack = std.ArrayList(*ast.Continuation).initCapacity(allocator, 8) catch return error.OutOfMemory;
    defer stack.deinit(allocator);
    stack.appendAssumeCapacity(cont);
    var tail = cont;
    if (cont.continuations.len > 0) {
        tail = @constCast(&cont.continuations[0]);
        while (tail.continuations.len > 0) {
            tail = @constCast(&tail.continuations[0]);
        }
        try stack.append(allocator, tail);
    }
    const parents = try allocator.alloc(*ast.Continuation, multi_line.len);
    defer allocator.free(parents);
    // Every stack entry pushed for a step item, tagged with the item's index —
    // a step's resolved parent can be an interior link of its own stitched
    // `|>` tail, never reachable as `&multi_line[i]`.
    var item_parents = std.ArrayList(struct { idx: usize, ptr: *ast.Continuation }).initCapacity(allocator, 8) catch return error.OutOfMemory;
    defer item_parents.deinit(allocator);
    for (multi_line, 0..) |*item, i| {
        // An arm or step binds to the last step at its own indentation level
        // (210_174) — pop everything deeper; the remaining top is the parent.
        while (stack.items.len > 1 and stack.items[stack.items.len - 1].indent > item.indent) {
            _ = stack.pop();
        }
        parents[i] = stack.items[stack.items.len - 1];
        if (isChainStep(item)) {
            // The step extends the chain — it is the new tail. Push its own
            // trailing inline `|>` links too; they share its line's indent, so
            // a later pop can never land between the item and its tail.
            var step = item;
            try stack.append(allocator, step);
            try item_parents.append(allocator, .{ .idx = i, .ptr = step });
            while (step.continuations.len > 0 and isChainStep(&step.continuations[step.continuations.len - 1])) {
                step = @constCast(&step.continuations[step.continuations.len - 1]);
                try stack.append(allocator, step);
                try item_parents.append(allocator, .{ .idx = i, .ptr = step });
            }
        }
    }

    // Pass 2 — attach. Children of an item's subtree (its own slot and any
    // interior tail links that ended up as parents) attach BEFORE the item is
    // copied into its own parent, so items process in descending index order
    // (a step's children always have higher indices). Then the seeded parents
    // (`cont` / tail) take the items resolved to them, subtrees already final.
    var i = multi_line.len;
    while (i > 0) {
        i -= 1;
        // Interior tail links first: realloc'ing the item's own children (the
        // appendResolved below) moves the objects these pointers address.
        for (item_parents.items) |entry| {
            if (entry.idx == i and entry.ptr != &multi_line[i]) {
                try appendResolved(allocator, entry.ptr, multi_line, parents);
            }
        }
        try appendResolved(allocator, &multi_line[i], multi_line, parents);
    }
    try appendResolved(allocator, tail, multi_line, parents);
    if (tail != cont) {
        try appendResolved(allocator, cont, multi_line, parents);
    }
}

/// Grows `parent.continuations` by every item in `multi_line` whose resolved
/// parent is `parent`, in source order, freeing the replaced slice.
fn appendResolved(allocator: std.mem.Allocator, parent: *ast.Continuation, multi_line: []ast.Continuation, parents: []const *ast.Continuation) !void {
    var count: usize = 0;
    for (parents) |p| {
        if (p == parent) count += 1;
    }
    if (count == 0) return;
    const old = parent.continuations;
    const kids = try allocator.alloc(ast.Continuation, old.len + count);
    @memcpy(kids[0..old.len], old);
    var at = old.len;
    for (multi_line, 0..) |*item, j| {
        if (parents[j] == parent) {
            kids[at] = item.*;
            at += 1;
        }
    }
    parent.continuations = kids;
    if (old.len > 0) allocator.free(old);
}

/// True when `s` carries a chain pipe `|>` at paren/brace depth 0 outside
/// string literals — the definition every `has_inline_chain` call site uses.
fn hasTopLevelChainPipe(s: []const u8) bool {
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;
    var i: usize = 0;
    while (i + 1 < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;
        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{') brace_depth += 1;
        if (c == '}') brace_depth -= 1;
        if (paren_depth == 0 and brace_depth == 0 and c == '|' and s[i + 1] == '>') return true;
    }
    return false;
}

/// First BIND colon at paren/brace depth 0 — a `:` whose previous non-blank
/// character is `)`, i.e. the `event(args): name` form. That is the head scan's
/// own definition of a bind colon (arg colons live inside the parens; a module
/// qualifier's colon precedes its `(`), applied to the WHOLE line instead of
/// only the first call, because in a chain the bind may sit on any step.
fn indexOfTopLevelBindColon(s: []const u8) ?usize {
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;
    var i: usize = 0;

    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;

        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{') brace_depth += 1;
        if (c == '}') brace_depth -= 1;

        if (c != ':' or paren_depth != 0 or brace_depth != 0) continue;
        var j = i;
        while (j > 0) {
            j -= 1;
            if (s[j] == ' ' or s[j] == '\t') continue;
            if (s[j] == ')') return i;
            break;
        }
    }

    return null;
}

/// Index of the first top-level construct/produce arrow — `=>` (construct) or
/// `->` (produce) — outside parens, braces, and string literals. An invocation
/// HEAD ends here: everything after the arrow is a bare-return continuation that
/// the caller re-parses from the original line. Used to isolate the head so the
/// source-block pre-checks never mistake a braced constructor payload
/// (`... => final { r }`) for a source block on the branch name (pinned 100_085).
fn indexOfTopLevelHeadArrow(s: []const u8) ?usize {
    return indexOfTopLevelOp(s, "=-", '>');
}

/// First `{` at paren depth 0 outside a string — the produce-stage
/// delimiter in `when c { f }`: the braces are stage syntax, never part of
/// the guard expression.
fn indexOfTopLevelBrace(s: []const u8) ?usize {
    var paren_depth: i32 = 0;
    var in_string = false;
    for (s, 0..) |c, i| {
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;
        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '{' and paren_depth == 0) return i;
    }
    return null;
}

/// Return `s` with a trailing `// ...` line comment removed (the `//` must be
/// outside a string literal). Used so body-glyph detection never trips on a
/// `->`/`|>`/`=>` that lives inside a trailing comment.
fn stripTrailingLineComment(s: []const u8) []const u8 {
    var in_string = false;
    var i: usize = 0;
    while (i + 1 < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;
        if (c == '/' and s[i + 1] == '/') {
            return lexer.trim(s[0..i]);
        }
    }
    return s;
}

/// Count the chain delimiters (`|>` and `=>`) at paren/brace/bracket depth 0,
/// outside strings and line comments — the same split predicate
/// parsePipelineSteps applies, so count k here means the flattened text holds
/// k delimiter-introduced segments. A leading `|>` (a line-start pipe step)
/// counts: it introduces the first step.
fn countChainDelimiters(s: []const u8) usize {
    var n: usize = 0;
    var depth: i32 = 0;
    var in_str = false;
    var k: usize = 0;
    while (k < s.len) {
        const c = s[k];
        if (in_str) {
            if (c == '"' and (k == 0 or s[k - 1] != '\\')) in_str = false;
            k += 1;
            continue;
        }
        if (c == '"') {
            in_str = true;
            k += 1;
            continue;
        }
        if (c == '/' and k + 1 < s.len and s[k + 1] == '/') {
            // Line comment: skip to end — single-line texts have no '\n'.
            while (k < s.len and s[k] != '\n') k += 1;
            continue;
        }
        if (c == '{' or c == '(' or c == '[') {
            depth += 1;
            k += 1;
            continue;
        }
        if (c == '}' or c == ')' or c == ']') {
            depth -= 1;
            k += 1;
            continue;
        }
        if (depth == 0 and k + 1 < s.len and s[k + 1] == '>' and (c == '|' or c == '=')) {
            n += 1;
            k += 1; // consume the '>' too — a delimiter never overlaps itself
        }
        k += 1;
    }
    return n;
}

/// `~event -> expr` is a bare-return implementation (the `->` twin of the `=>`
/// branch constructor). Distinguished from a call-site `~event(args) -> d` bind
/// by the absence of call parens on the event name: an impl has a top-level `->`
/// with no `(` before it.
fn isBareReturnImpl(s: []const u8) bool {
    const arrow = indexOfTopLevelArrow(s) orelse return false;
    // A call site (`~event(args): b`) has parens on the name — not an impl.
    if (std.mem.indexOfScalar(u8, s[0..arrow], '(') != null) return false;
    // A bare-return body is a single value expression. If it carries top-level
    // branch continuations (`|` / `|>`) it's continuation/tap syntax (e.g. the
    // abandoned `~src -> * | branch` output-tap form), not a bare return — let it
    // fall through to the invocation path, which rejects a stray top-level `->`.
    const body = s[arrow + 2 ..];
    var depth: i32 = 0;
    var in_str = false;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const c = body[i];
        if (c == '"' and (i == 0 or body[i - 1] != '\\')) {
            in_str = !in_str;
            continue;
        }
        if (in_str) continue;
        if (c == '(' or c == '{' or c == '[') {
            depth += 1;
        } else if (c == ')' or c == '}' or c == ']') {
            depth -= 1;
        } else if (depth == 0 and c == '|') {
            return false;
        }
    }
    return true;
}

const ReturnArrowSplit = struct {
    head: []const u8, // decl tail with the `-> T` suffix removed (NOT owned — slice of input)
    return_type: ?[]const u8 = null, // owned dupe, or null
    return_phantom: ?[]const u8 = null, // owned dupe, or null
};

/// Split a `-> T` (optionally `-> *R<phantom>`) return suffix off an event/flow
/// decl tail. Scans at bracket/brace/angle/paren depth 0 so an arrow inside a
/// `{...}` input payload, a `<...>` phantom, or `[...]` annotation is ignored —
/// only the top-level return arrow is split. Caller owns the duped type/phantom.
/// This is the event-level analogue of the effect-branch `-> U` resume parsing.
///
/// `decl_line` is the 1-based line `s` was written on. It must be passed in:
/// by the time this runs the cursor has already advanced past the declaration,
/// so deriving a location from `self.current` here blames the line after the
/// one at fault — which on a file ending in the declaration is past EOF.
/// Does this Koru surface type text contain the raw Zig byte slice anywhere?
/// The rule is CONTAINMENT, not equality: `?[]const u8`, `[][]const u8`,
/// `[]const []const u8`, `*[]const u8` and `Handle<[]const u8>` are all host
/// syntax reaching the surface, and an equality wall let every one of them
/// walk past (510_108: "a wall matched by spelling is not a wall; it is a
/// spell-checker"). Quote-aware so a string-literal default value is data,
/// never a trigger.
fn surfaceTypeContainsRawByteSlice(text: []const u8) bool {
    var i: usize = 0;
    var in_string = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_string) {
            if (c == '\\' and i + 1 < text.len) {
                i += 1;
            } else if (c == '"') {
                in_string = false;
            }
            continue;
        }
        if (c == '"') {
            in_string = true;
            continue;
        }
        if (std.mem.startsWith(u8, text[i..], "[]const u8")) return true;
    }
    return false;
}

fn splitTrailingReturnArrow(self: *Parser, s: []const u8, decl_line: usize) !ReturnArrowSplit {
    var depth: i32 = 0;
    var in_string = false;
    var i: usize = 0;
    var arrow_at: ?usize = null;
    while (i + 1 < s.len) : (i += 1) {
        const c = s[i];
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;
        if (c == '(' or c == '{' or c == '[' or c == '<') {
            depth += 1;
        } else if (c == ')' or c == '}' or c == ']' or c == '>') {
            depth -= 1;
        } else if (depth == 0 and c == '-' and s[i + 1] == '>') {
            arrow_at = i;
            break;
        }
    }
    if (arrow_at == null) return .{ .head = s };

    const head = lexer.trim(s[0..arrow_at.?]);
    var rt = lexer.trim(s[arrow_at.? + 2 ..]);
    // A trailing line comment is not part of the type. Branch payloads have
    // always dropped theirs; the bare-return suffix did not, so
    // `-> *Data<gc>  // GC-managed` carried the prose into the emitted Zig as
    // `pub const Output = *Data  // GC-managed;` (524). Scan at depth 0 and
    // outside strings so a `//` inside `{ ... }` or a literal survives.
    {
        var cdepth: i32 = 0;
        var cin_str = false;
        var k: usize = 0;
        while (k + 1 < rt.len) : (k += 1) {
            const c = rt[k];
            if (c == '"' and (k == 0 or rt[k - 1] != '\\')) {
                cin_str = !cin_str;
                continue;
            }
            if (cin_str) continue;
            if (c == '(' or c == '{' or c == '[' or c == '<') {
                cdepth += 1;
            } else if (c == ')' or c == '}' or c == ']' or c == '>') {
                cdepth -= 1;
            } else if (cdepth == 0 and c == '/' and rt[k + 1] == '/') {
                rt = lexer.trim(rt[0..k]);
                break;
            }
        }
    }
    var return_phantom: ?[]const u8 = null;
    // Capture a trailing `<phantom>` on the return type, mirroring the
    // effect-branch resume-type phantom capture at the `| !` parser.
    rt = try self.splitTrailingPhantomOwned(rt, &return_phantom);
    // `[]const u8` is not a Koru surface type in a return position either — the
    // same wall as payloads, on the phantom-stripped base. `string` is the
    // canonical text type; the slice is only the Zig lowering.
    if (surfaceTypeContainsRawByteSlice(rt)) {
        return self.fail(
            .PARSE003,
            decl_line,
            1,
            "'[]const u8' is not a Koru return type. Use 'string' for text — it lowers to []const u8 for Zig",
            .{},
        );
    }
    const return_type: ?[]const u8 = if (rt.len > 0) try self.allocator.dupe(u8, rt) else null;
    return .{ .head = head, .return_type = return_type, .return_phantom = return_phantom };
}

/// A `-> {` that does not close on the decl line continues on the following
/// lines until braces balance. Twin of `parseEventInputShapeFromFollowingLines`
/// (the INPUT shape); this is the RETURN type. Without it, a `.k` file's
/// per-line `~` synthesis treats `processor_name: string,` as a new construct
/// (KORU040), and a `.kz` file treats those lines as host Zig.
fn finishOpenReturnType(self: *Parser, return_type: *?[]const u8, start_line: usize) !void {
    const rt = return_type.* orelse return;
    if (netBraces(rt) <= 0) return;

    var buf = std.ArrayList(u8).initCapacity(self.allocator, rt.len + 64) catch unreachable;
    errdefer buf.deinit(self.allocator);
    try buf.appendSlice(self.allocator, rt);

    while (self.current < self.lines.len and netBraces(buf.items) > 0) {
        const raw = self.lines[self.current];
        self.current += 1;
        const trimmed = lexer.trim(raw);
        if (trimmed.len == 0) continue;
        if (lexer.isCommentLine(raw)) continue;
        try buf.append(self.allocator, ' ');
        try buf.appendSlice(self.allocator, trimmed);
    }
    if (netBraces(buf.items) > 0) {
        return self.fail(
            .PARSE001,
            start_line,
            1,
            "unclosed '{{' in tor return type — close the record (`-> {{ a: T, b: U }}`)",
            .{},
        );
    }
    self.allocator.free(rt);
    return_type.* = try buf.toOwnedSlice(self.allocator);
}

/// A `-> { ... }` type string carrying exactly ONE top-level field. Such a
/// single-field record collapses to the scalar (`-> T`) in every produce
/// position — bare return (`-> { a }`, 210_149) and effect-arm resume
/// (`! ask -> { a }`, 210_150) — the produce-side twin of the single-field
/// branch-payload rule (2032/8680). Legal forms are the scalar `-> T` or a
/// multi-field record `-> { a, b, ... }`. Returns false for scalars (no
/// braces), empty braces (a distinct error), and 2+-field records.
fn isSingleFieldRecordType(t: []const u8) bool {
    const s = std.mem.trim(u8, t, " \t");
    if (s.len < 2 or s[0] != '{' or s[s.len - 1] != '}') return false;
    const inner = std.mem.trim(u8, s[1 .. s.len - 1], " \t");
    if (inner.len == 0) return false;
    // Count top-level fields = top-level commas + 1 (commas nested in
    // <>/{}/[]/() — e.g. a phantom `*H<owned!>` or nested record — don't split).
    var depth: i32 = 0;
    var fields: usize = 1;
    for (inner) |c| {
        switch (c) {
            '<', '{', '[', '(' => depth += 1,
            '>', '}', ']', ')' => depth -= 1,
            ',' => if (depth == 0) {
                fields += 1;
            },
            else => {},
        }
    }
    return fields == 1;
}

/// Find '{' at top level (not inside (), [] or strings)
/// startsWithKeyword: true iff `s` begins with `keyword` AND the next char is
/// a non-identifier (whitespace / `{` / `(` / EOL). Prevents `~process_int`
/// from being mis-classified as `~proc`, etc.
fn startsWithKeyword(s: []const u8, keyword: []const u8) bool {
    if (!std.mem.startsWith(u8, s, keyword)) return false;
    if (s.len == keyword.len) return true;
    const next = s[keyword.len];
    return !(std.ascii.isAlphanumeric(next) or next == '_');
}

fn findTopLevelBrace(s: []const u8) ?usize {
    var paren_depth: i32 = 0;
    var bracket_depth: i32 = 0;
    var in_string = false;

    for (s, 0..) |c, i| {
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }

        if (in_string) continue;

        if (c == '(') paren_depth += 1;
        if (c == ')') paren_depth -= 1;
        if (c == '[') bracket_depth += 1;
        if (c == ']') bracket_depth -= 1;

        if (c == '{' and paren_depth == 0 and bracket_depth == 0) {
            return i;
        }
    }

    return null;
}

/// The first top-level `|` in an invocation head that is a VARIANT tag, not a
/// `|>` chain marker — `blur|gpu` and `init(Body)|gpu` both split here, while
/// `a() |> b()` keeps its pipe (the chain `|` is followed by `>`; a variant
/// tag never is). Quote/paren/brace-aware so a literal or argument can't fake
/// a variant split. Null when the head carries no variant.
fn findTopLevelVariantPipe(s: []const u8) ?usize {
    var paren_depth: i32 = 0;
    var brace_depth: i32 = 0;
    var in_string = false;

    for (s, 0..) |c, i| {
        if (c == '"' and (i == 0 or s[i - 1] != '\\')) {
            in_string = !in_string;
            continue;
        }
        if (in_string) continue;

        switch (c) {
            '(' => paren_depth += 1,
            ')' => paren_depth -= 1,
            '{' => brace_depth += 1,
            '}' => brace_depth -= 1,
            '|' => {
                if (paren_depth == 0 and brace_depth == 0 and (i + 1 >= s.len or s[i + 1] != '>')) {
                    return i;
                }
            },
            else => {},
        }
    }

    return null;
}

/// Parser error set - explicit to avoid circular dependency issues
pub const ParseError = error{
    OutOfMemory,
    InvalidSyntax,
    UnexpectedEOF, // Match the actual error used in the code
    InvalidEventDeclaration,
    InvalidProcDeclaration,
    InvalidFlowSyntax,
    InvalidContinuation,
    MissingEventImplementation,
    DuplicateDeclaration,
    TypeRegistryError,
};

/// Result of parsing that includes both the AST and type registry
pub const ParseResult = struct {
    source_file: ast.Program,
    registry: type_registry.TypeRegistry,

    pub fn deinit(self: *ParseResult) void {
        self.source_file.deinit();
        self.registry.deinit();
    }
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    lines: [][]const u8,
    current: usize,
    reporter: errors.ErrorReporter,

    // Parser state
    context_stack: std.ArrayList(Context),
    // Events can be implemented by procs or subflows
    registry: type_registry.TypeRegistry, // Type registry for all declarations

    // Content after the closing `}` of a MULTI-LINE event input shape (the
    // `-> SiteResult` of a `}\n`-closing decl). parseEventInputShapeFromLine
    // stashes it here because its return value is the Shape alone; the event
    // decl parser consumes it as the bare-return suffix. Single-line decls
    // never set this — their post-shape text is handled on the decl line.
    multiline_shape_tail: ?[]const u8 = null,
    /// 1-based line the stashed tail was written on — the shape's CLOSING line,
    /// not the tor header. A diagnostic about `} -> T` belongs on the line the
    /// author wrote it on.
    multiline_shape_tail_line: usize = 0,

    // Flag to indicate if we're parsing the compiler bootstrap library
    // When true, procs in this file cannot use inline flows (metacircular requirement)
    is_compiler_library: bool,

    // True when parsing a `.k` file: pure Koru, no host lines. The `~` host->Koru
    // switch is forbidden at line start (there is no host to switch from); every
    // construct line is Koru. `//` comments are handled by the Koru parser itself
    // (no host backend to forward them to).
    is_k: bool,

    // True when parsing a `.kmd` file: the host text is Markdown — document
    // lines, not code (docs/KMD.md). `kmd_fence` is the one bit of state the
    // classification needs: inside a fenced code block every line is document
    // text, sigils included.
    is_kmd: bool,
    kmd_fence: ?KmdFence = null,

    // Whole-line comment-block tracking (see ast.Comment). `pending_comment_*`
    // marks the open run of comment-or-blank lines at top level; `first` is
    // the first comment line's index, `last` the most recent one (blanks
    // between them ride inside the emitted content). `comment_block_open` is
    // the `/* … */` state for c-style host facets — it only ever lives inside
    // an open run (a run ends at the first non-comment line, where it is
    // false). `c_style_comments` is true for `.kjs`/`.kc`/`.kcs`/`.kgpu` —
    // Zig and `.k` have no block comments.
    c_style_comments: bool = false,
    pending_comment_first: ?usize = null,
    pending_comment_last: usize = 0,
    comment_block_open: bool = false,

    // FOUNDATIONAL: Module context for all parsed items
    module_name: []const u8, // Canonical module path (e.g., "input", "lib/fs")

    // Global inline flow counter - must match emitter's global numbering
    // Monotonic counter for the synthetic temp a bind-position destructure
    // (`~f(): { x } |>`) binds the return to before emitting per-field consts.
    destructure_ret_counter: u32 = 0,

    // Rationale prose from the vertical annotation block currently being
    // attached. A vertical block is flattened to a synthetic `~[a|b]construct`
    // line and re-parsed, so the prose cannot ride the text — it waits here and
    // the decl constructor takes it. Owned; replaced or freed, never leaked.
    pending_prose: []const u8 = "",

    // Part declarations (`part <tag>` / `~part <tag>`). Collected here,
    // outside `items`, so no downstream pass ever sees one — the loader
    // consumes the slice and merges the part files' items instead. Owned;
    // transferred to ast.Program.parts on success (field reset to empty),
    // freed by deinit on error paths.
    parts: std.ArrayList(ast.PartDecl) = .{ .items = &.{}, .capacity = 0 },

    // Lines written back into `self.lines` by `~` synthesis and import-gate
    // normalization are allocPrint'd — every other entry is a borrowed slice
    // of `source`, so these need explicit freeing in deinit.
    synthesized_lines: std.ArrayList([]u8) = .{ .items = &.{}, .capacity = 0 },

    // Parse mode: false = lenient (continue past errors), true = fail-fast (stop at first error)
    fail_fast: bool,

    // Set true when parse() succeeds and registry ownership moves to ParseResult
    registry_transferred: bool,

    // Compiler flags for conditional compilation (e.g., ~[profile]import)
    compiler_flags: []const []const u8,
    // False while parsing for --help: gate exclusion verdicts are build
    // diagnostics and must never reach help output.
    report_gates: bool = true,
    // Process env for the import gate's provider chain (cflags → env →
    // absent-is-false). Built lazily on the first gated import.
    gate_env_map: ?std.process.EnvMap = null,

    // Module resolver for imports (null for bootstrap/help parsing)
    resolver: ?*ModuleResolver,

    const Context = union(enum) {
        top_level,
        in_event,
        in_proc,
        in_subflow_impl,
        in_flow,
        in_continuation: struct {
            branch: []const u8,
            binding: ?[]const u8,
        },
    };

    /// Report a parse error and fail with `error.ParseError`.
    fn fail(self: *Parser, code: errors.ErrorCode, line: usize, column: usize, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, ParseError } {
        self.reporter.addError(code, line, column, fmt, args) catch return error.OutOfMemory;
        return error.ParseError;
    }

    /// Report a parse error with a teaching hint and fail with `error.ParseError`.
    fn failWithHint(self: *Parser, code: errors.ErrorCode, line: usize, column: usize, comptime fmt: []const u8, args: anytype, comptime hint_fmt: []const u8, hint_args: anytype) error{ OutOfMemory, ParseError } {
        self.reporter.addErrorWithHint(code, line, column, fmt, args, hint_fmt, hint_args) catch return error.OutOfMemory;
        return error.ParseError;
    }

    fn isInProc(self: *Parser) bool {
        // Check if any context in the stack allows full expressions
        // Both procs and subflow impls are implementation code that allows arithmetic/complex expressions
        for (self.context_stack.items) |ctx| {
            switch (ctx) {
                .in_proc, .in_subflow_impl => return true,
                else => {},
            }
        }
        return false;
    }

    /// Get current source location for error reporting and AST metadata
    fn getCurrentLocation(self: *Parser) errors.SourceLocation {
        return self.getLineLocation(self.current, 0);
    }

    /// Replace `self.lines[idx]` with an owned synthesized line, tracked for
    /// deinit — the array's other entries are borrowed source slices.
    fn setSynthesizedLine(self: *Parser, idx: usize, owned: []u8) !void {
        errdefer self.allocator.free(owned);
        try self.synthesized_lines.append(self.allocator, owned);
        self.lines[idx] = owned;
    }

    /// Whole-line comment predicate for the top-level item loop. `//` counts
    /// in every non-`.kmd` facet; `/* … */` counts only for c-style host
    /// facets (`.kjs`/`.kc`/`.kcs`/`.kgpu` — Zig and `.k` have no block
    /// comments). `comment_block_open` tracks an unclosed block across lines;
    /// it only ever lives inside an open comment run — a run ends at the
    /// first non-comment line, where the state is false. A line is comment
    /// content only when the comment owns the WHOLE line: `code // note` and
    /// `code /* note */` stay host bytes, as does `*/ code` closing a block.
    fn lineIsCommentContent(self: *Parser, line: []const u8) bool {
        if (self.is_kmd) return false;
        const t = lexer.trim(line);
        if (t.len == 0) return false;
        if (self.comment_block_open) {
            if (std.mem.indexOf(u8, t, "*/")) |close| {
                self.comment_block_open = false;
                return lexer.trim(t[close + 2 ..]).len == 0;
            }
            return true;
        }
        if (std.mem.startsWith(u8, t, "//")) return true;
        if (!self.c_style_comments or !std.mem.startsWith(u8, t, "/*")) return false;
        if (std.mem.indexOf(u8, t[2..], "*/")) |close| {
            return lexer.trim(t[2 + close + 2 ..]).len == 0;
        }
        self.comment_block_open = true;
        return true;
    }

    /// Emit the accumulated comment run as one `.comment` item. Content is
    /// the verbatim source slice from the first to the last comment line —
    /// interior blank lines ride inside, edge blanks are excluded by
    /// construction. Host-facet comment lines already became `host_line`
    /// items on their way through; this is the additive semantic twin.
    fn flushCommentBlock(self: *Parser, items: *std.ArrayList(ast.Item)) !void {
        const first = self.pending_comment_first orelse return;
        const last = self.pending_comment_last;
        self.pending_comment_first = null;
        self.comment_block_open = false;
        var content = std.ArrayList(u8){};
        defer content.deinit(self.allocator);
        for (self.lines[first .. last + 1], first..) |l, i| {
            if (i > first) try content.append(self.allocator, '\n');
            try content.appendSlice(self.allocator, l);
        }
        try items.append(self.allocator, .{ .comment = .{
            .content = try content.toOwnedSlice(self.allocator),
            .location = self.getLineLocation(first, lexer.getIndent(self.lines[first])),
            .module = try self.allocator.dupe(u8, self.module_name),
        } });
    }

    /// `for (expr) |capture|` followed by a Koru-construct body: the brace+
    /// capture spelling of a loop is not Koru (`for(expr) ! each ... |
    /// done ...` chains) and a `~`-led block under it can only be intended
    /// Koru — Zig/JS host bodies never contain `~` lines (proc|zig bodies
    /// are opaque and never reach this loop). The lookahead is what keeps
    /// legitimate host `for (...) |x| {` lines inside fn bodies passing
    /// through: their next line is host code, not a `~` construct.
    fn forCaptureWithKoruBody(self: *Parser, line: []const u8) bool {
        var rest = line;
        if (!std.mem.startsWith(u8, rest, "for")) return false;
        rest = rest[3..];
        if (rest.len == 0 or (rest[0] != ' ' and rest[0] != '\t' and rest[0] != '(')) return false;
        while (rest.len > 0 and (rest[0] == ' ' or rest[0] == '\t')) rest = rest[1..];
        if (rest.len == 0 or rest[0] != '(') return false;
        var depth: usize = 0;
        var i: usize = 0;
        var closed = false;
        while (i < rest.len) : (i += 1) {
            switch (rest[i]) {
                '(' => depth += 1,
                ')' => {
                    depth -= 1;
                    if (depth == 0) {
                        i += 1;
                        closed = true;
                        break;
                    }
                },
                else => {},
            }
        }
        if (!closed) return false;
        rest = rest[i..];
        while (rest.len > 0 and (rest[0] == ' ' or rest[0] == '\t')) rest = rest[1..];
        if (rest.len == 0 or rest[0] != '|') return false;
        const close = std.mem.indexOfScalar(u8, rest[1..], '|') orelse return false;
        if (close == 0) return false;
        // Lookahead: first non-blank, non-`//`-comment line after this one
        // must open with `~` — the Koru-construct marker that proves the
        // `{` body was meant as Koru, not host code.
        var scan = self.current + 1;
        while (scan < self.lines.len) : (scan += 1) {
            const t = lexer.trim(self.lines[scan]);
            if (t.len == 0) continue;
            if (std.mem.startsWith(u8, t, "//")) continue;
            return t.len > 0 and t[0] == '~';
        }
        return false;
    }

    /// Append the current line as a host_line item (verbatim host bytes —
    /// code in `.kz`/`.kjs`/…, document text in `.kmd`). Does not advance
    /// the cursor; callers own `self.current`.
    fn appendHostLine(self: *Parser, items: *std.ArrayList(ast.Item), line: []const u8) !void {
        const owned_line = try self.allocator.dupe(u8, line);
        try items.append(self.allocator, .{ .host_line = .{
            .content = owned_line,
            .location = self.getCurrentLocation(),
            .module = try self.allocator.dupe(u8, self.module_name),
        } });
    }

    /// Get source location for a specific line and indent. `indent` is the
    /// line's leading-space COUNT (0-based offset of the first non-space
    /// char); `column` is 1-based, so the stored value is `indent + 1` — the
    /// column of that first char. Callers with no column at all pass 0,
    /// which lands the caret on column 1.
    fn getLineLocation(self: *Parser, line_idx: usize, indent: usize) errors.SourceLocation {
        return .{
            .file = self.reporter.file_name,
            .line = if (line_idx < self.lines.len) line_idx + 1 else self.lines.len,
            .column = indent + 1,
        };
    }

    /// The recorded location of a DECLARATION: the USER's file line where the
    /// declaration STARTS. By the time the decl struct is built the cursor has
    /// consumed the whole declaration, so `getCurrentLocation()` names the line
    /// AFTER the body, in injected-buffer coordinates — and a consumer of
    /// `--ast-json` reads stored locations raw, with no reporter translation to
    /// save it (210_164 pins the correction). Injected compiler-module nodes
    /// keep the parse coordinate; this is for USER declarations only.
    fn getUserDeclStartLocation(self: *Parser, start_line_index: usize) errors.SourceLocation {
        var line = start_line_index + 1;
        if (line > self.reporter.injection_line_count) {
            line -= self.reporter.injection_line_count;
        }
        return .{
            .file = self.reporter.file_name,
            .line = line,
            .column = lexer.getIndent(self.lines[start_line_index]) + 1,
        };
    }

    /// Read a source file for [type]"path" syntax
    /// Resolves relative paths from the current file's directory
    fn readSourceFile(self: *Parser, path: []const u8) ![]const u8 {
        const fs = std.fs;

        // Get the directory of the current file being parsed
        const current_file = self.reporter.file_name;
        const dir_end = std.mem.lastIndexOf(u8, current_file, "/") orelse 0;
        const current_dir = if (dir_end > 0) current_file[0..dir_end] else ".";

        // Build full path (relative to current file's directory)
        var full_path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const full_path = if (path[0] == '/' or path[0] == '~')
            // Absolute path - use as-is
            path
        else blk: {
            // Relative path - resolve from current file's directory
            const written = std.fmt.bufPrint(&full_path_buf, "{s}/{s}", .{ current_dir, path }) catch {
                return error.PathTooLong;
            };
            break :blk written;
        };

        // Open and read the file
        const file = fs.cwd().openFile(full_path, .{}) catch |err| {
            return err;
        };
        defer file.close();

        const content = file.readToEndAlloc(self.allocator, 10 * 1024 * 1024) catch |err| {
            return err;
        };

        return content;
    }

    /// Find the LAST file-source closure in trimmed text: either the typed
    /// `<type>"path"` form or the bare `@"path"` form. Returns the index of the
    /// `@`/`>` (the char before the opening quote) and whether the form is
    /// typed. When both appear, the later one is the real closure.
    ///
    /// The scan tracks string literals so a `>"`/`@"` pair INSIDE a quoted
    /// string is not mistaken for a closure — a terminal like
    /// `print.ln("…<none>")` ends with the `>` of `<none>` right before the
    /// string's own closing quote, and `@"` can appear inside template text.
    /// Escaped quotes (`\"`) inside a string do not toggle the string state.
    ///
    /// Depth-aware: a marker inside `(...)` or `{...}` is not a closure —
    /// `f(@"x")` used to be ripped apart here (`f(` parsed as the invocation,
    /// `x` as the file path) and die as "unbalanced parentheses" instead of
    /// reaching the argument parser's refusal that names the `@` (100_089).
    /// `name(args) @"path"` still fires — the parens close before the marker.
    fn findFileSourceMarker(trimmed: []const u8) ?FileSourceMarker {
        var result: ?FileSourceMarker = null;
        var in_string = false;
        var paren_depth: usize = 0;
        var brace_depth: usize = 0;
        var i: usize = 0;
        while (i + 1 < trimmed.len) : (i += 1) {
            const c = trimmed[i];
            if (c == '\\') {
                i += 1;
                continue;
            }
            if (c == '"') {
                in_string = !in_string;
                continue;
            }
            if (in_string) continue;
            switch (c) {
                '(' => paren_depth += 1,
                ')' => paren_depth -|= 1,
                '{' => brace_depth += 1,
                '}' => brace_depth -|= 1,
                else => {},
            }
            if (paren_depth == 0 and brace_depth == 0) {
                if (c == '>' and trimmed[i + 1] == '"') {
                    result = .{ .marker_idx = i, .typed = true };
                } else if (c == '@' and trimmed[i + 1] == '"') {
                    result = .{ .marker_idx = i, .typed = false };
                }
            }
        }
        return result;
    }

    /// Split the invocation text off the front of a `@"path"` file-source
    /// closure. The typed `<type>"path"` echo was removed (2026-10-24) — the
    /// kind tag is declared once on the parameter (`source: Source[kind]`),
    /// never repeated at the call site.
    fn splitFileSource(self: *Parser, trimmed: []const u8, marker_idx: usize) []const u8 {
        _ = self;
        return lexer.trim(trimmed[0..marker_idx]);
    }

    /// Extract a `: bind` from the tail after a file-source closing quote.
    /// Returns the bind name (allocated) and the remaining tail after the bind.
    fn extractFileBindTail(self: *Parser, tail: []const u8, location: errors.SourceLocation) anyerror!struct { bind: ?[]const u8, rest: []const u8 } {
        var rest = tail;
        var bind: ?[]const u8 = null;
        if (std.mem.startsWith(u8, rest, ":")) {
            const bind_rest = lexer.trim(rest[1..]);
            if (bind_rest.len > 0 and bind_rest[0] == '{') {
                return self.fail(.PARSE001, location.line - 1, 0, "destructure bind after a file source is not supported yet", .{});
            }
            var bind_end: usize = bind_rest.len;
            for (bind_rest, 0..) |c, k| {
                if (c == ' ' or c == '\t' or c == '|') {
                    bind_end = k;
                    break;
                }
            }
            bind = try self.allocator.dupe(u8, bind_rest[0..bind_end]);
            rest = lexer.trim(bind_rest[bind_end..]);
        }
        return .{ .bind = bind, .rest = rest };
    }

    pub fn init(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8, compiler_flags: []const []const u8, resolver: ?*ModuleResolver) !Parser {
        // Parser init
        var lines_list = try std.ArrayList([]const u8).initCapacity(allocator, 8);
        var iter = std.mem.splitScalar(u8, source, '\n');
        while (iter.next()) |line| {
            try lines_list.append(allocator, line);
        }
        // Lines parsed

        var context_stack = try std.ArrayList(Context).initCapacity(allocator, 8);
        try context_stack.append(allocator, .top_level);

        // Derive module name from file_name
        // Module name is the filename with its Koru extension stripped.
        // Examples:
        //   "input.kz" → "input"
        //   "test_lib/graphics.kjs" → "graphics"
        //   "koru_std/profiler.kz" → "profiler"
        // This enables circular imports and consistent naming across the codebase
        const basename = std.fs.path.basename(file_name);
        const file_ext = file_types.koruExtensionOf(basename);
        const module_name = blk: {
            if (file_ext) |ext| {
                const name_without_ext = basename[0 .. basename.len - ext.len];
                break :blk try allocator.dupe(u8, name_without_ext);
            } else {
                break :blk try allocator.dupe(u8, basename);
            }
        };
        // `.k` is the pure-Koru contract/source file: no host bytes, no `~`.
        const is_k = if (file_ext) |ext| std.mem.eql(u8, ext, ".k") else false;
        // `.kmd` is the document host — Markdown hostlines (docs/KMD.md).
        const is_kmd = if (file_ext) |ext| std.mem.eql(u8, ext, ".kmd") else false;
        // `/* … */` block comments exist in the c-style hosts only — Zig has
        // `//` alone, `.k` has no host at all.
        const c_style_comments = if (file_ext) |ext|
            std.mem.eql(u8, ext, ".kjs") or std.mem.eql(u8, ext, ".kc") or
                std.mem.eql(u8, ext, ".kcs") or std.mem.eql(u8, ext, ".kgpu")
        else
            false;

        return Parser{
            .allocator = allocator,
            .lines = try lines_list.toOwnedSlice(allocator),
            .current = 0,
            .reporter = try errors.ErrorReporter.init(allocator, file_name, source),
            .context_stack = context_stack,
            // No subflow tracking needed - events are the interface
            .registry = type_registry.TypeRegistry.init(allocator),
            .is_compiler_library = false, // Default to false, caller can set if needed
            .is_k = is_k,
            .is_kmd = is_kmd,
            .c_style_comments = c_style_comments,
            .module_name = module_name,
            .fail_fast = false, // Default to lenient mode (continue past errors)
            .registry_transferred = false,
            .compiler_flags = compiler_flags, // Flags for conditional imports
            .resolver = resolver, // Module resolver for import paths
        };
    }

    pub fn deinit(self: *Parser) void {
        if (self.pending_prose.len > 0) self.allocator.free(self.pending_prose);
        if (self.gate_env_map) |*m| m.deinit();
        for (self.synthesized_lines.items) |l| self.allocator.free(l);
        self.synthesized_lines.deinit(self.allocator);
        self.allocator.free(self.lines);
        self.reporter.deinit();
        self.context_stack.deinit(self.allocator);
        self.allocator.free(self.module_name);

        // Free subflow names
        // Clean shutdown
        if (!self.registry_transferred) {
            self.registry.deinit();
        }
    }

    /// Create an error node for lenient parsing mode
    /// Captures the raw source text and error details for IDE tooling
    fn createErrorNode(self: *Parser, start_line: usize, end_line: usize) !ast.ParseErrorNode {
        // Capture the raw text that failed to parse
        const actual_end = @min(end_line, self.lines.len);
        var raw_text_list = try std.ArrayList(u8).initCapacity(self.allocator, 256);
        defer raw_text_list.deinit(self.allocator);

        for (start_line..actual_end) |i| {
            if (i < self.lines.len) {
                try raw_text_list.appendSlice(self.allocator, self.lines[i]);
                try raw_text_list.append(self.allocator, '\n');
            }
        }

        // Get the last error from reporter (the one that just occurred)
        const last_error = if (self.reporter.errors.items.len > 0)
            self.reporter.errors.items[self.reporter.errors.items.len - 1]
        else
            // Fallback if no error was recorded
            errors.ParseError{
                .code = .PARSE001,
                .message = try self.allocator.dupe(u8, "parse error"),
                .location = self.getCurrentLocation(),
                .hint = null,
            };

        return ast.ParseErrorNode{
            .error_code = last_error.code,
            .message = try self.allocator.dupe(u8, last_error.message),
            .location = last_error.location,
            .raw_text = try raw_text_list.toOwnedSlice(self.allocator),
            .hint = if (last_error.hint) |h| try self.allocator.dupe(u8, h) else null,
        };
    }

    /// Recover to the next Koru construct (next line starting with ~)
    /// Used in lenient parsing mode to skip past errors
    fn recoverToNextConstruct(self: *Parser) void {
        // Scan forward to next line starting with ~
        while (self.current < self.lines.len) {
            self.current += 1;
            if (self.current >= self.lines.len) break;

            const line = self.lines[self.current];
            const trimmed = lexer.trim(line);
            if (lexer.startsWith(trimmed, "~")) break;
        }
    }

    /// Rejects `name: value` at a call site when the value, if punned, would
    /// produce the same name — e.g. `echo(v: v)` or `echo(v: p.x.v)`. The
    /// punned forms (`echo(v)`, `echo(p.x.v)`) are canonical; the explicit
    /// label adds nothing and is forbidden.
    fn checkRedundantPunning(self: *Parser, parsed_args: []const lexer.ArgPair, line: usize) !void {
        for (parsed_args) |arg| {
            if (lexer.isRedundantExplicitLabel(arg)) {
                return self.failWithHint(
                    .PARSE005,
                    line,
                    1,
                    "redundant explicit label '{s}:' — the value '{s}' already puns to '{s}'",
                    .{ arg.name, arg.value, arg.name },
                    "drop the label: write '{s}' instead of '{s}: {s}'",
                    .{ arg.value, arg.name, arg.value },
                );
            }
        }
    }

    fn redundantLabelSite(self: *Parser, name: []const u8, value: []const u8) struct { line: usize, column: usize } {
        const prefix = std.fmt.allocPrint(self.allocator, "{s}:", .{name}) catch return .{ .line = self.current, .column = 1 };
        defer self.allocator.free(prefix);
        var idx = self.current;
        while (idx > 0) {
            idx -= 1;
            const raw = self.lines[idx];
            const indent = lexer.getIndent(raw);
            const trimmed = lexer.trim(raw);
            var start: usize = 0;
            while (std.mem.indexOfPos(u8, trimmed, start, prefix)) |pos| {
                const rest = std.mem.trim(u8, trimmed[pos + prefix.len ..], " \t\r\n");
                if (std.mem.startsWith(u8, rest, value)) {
                    const after = rest[value.len..];
                    if (after.len == 0 or after[0] == ',' or after[0] == '}' or std.ascii.isWhitespace(after[0])) {
                        return .{ .line = idx + 1, .column = indent + pos + 1 };
                    }
                }
                start = pos + 1;
            }
        }
        return .{ .line = self.current, .column = 1 };
    }

    pub fn parse(self: *Parser) !ParseResult {
        // Parse all items in the source file
        // Starting parse

        var items = try std.ArrayList(ast.Item).initCapacity(self.allocator, 8);
        errdefer {
            for (items.items) |*item| {
                item.deinit(self.allocator);
            }
            items.deinit(self.allocator);
        }

        var module_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        errdefer {
            for (module_annotations.items) |annotation| {
                self.allocator.free(annotation);
            }
            module_annotations.deinit(self.allocator);
        }

        // `.kmd` modules are implicitly comptime (docs/KMD.md): the file's
        // constructs evaluate at compile time and the residue is the document.
        if (self.is_kmd) {
            try module_annotations.append(self.allocator, try self.allocator.dupe(u8, "comptime"));
        }

        // Part declarations ride the parser field (parsePartDecl appends).
        // On error, free what was collected and reset so deinit no-ops.
        errdefer {
            for (self.parts.items) |part| {
                self.allocator.free(part.tag);
            }
            self.parts.deinit(self.allocator);
            self.parts = .{ .items = &.{}, .capacity = 0 };
        }

        // Parse each line
        while (self.current < self.lines.len) {
            // Process line

            var line = self.lines[self.current];
            var trimmed = lexer.trim(line);

            // Whole-line comment blocks: comment lines accumulate (blank
            // lines don't break a run) and flush as ONE `.comment` item when
            // code resumes. Dispatch below is untouched — comment lines in
            // host facets still become `host_line` items on their way through;
            // this only observes and emits the additive semantic twin.
            if (self.pending_comment_first == null) self.comment_block_open = false;
            const comment_content = self.lineIsCommentContent(line);
            if (self.pending_comment_first != null and trimmed.len != 0 and !comment_content) {
                try self.flushCommentBlock(&items);
            }
            if (comment_content) {
                if (self.pending_comment_first == null) self.pending_comment_first = self.current;
                self.pending_comment_last = self.current;
            }

            // `.kmd`: the host text is Markdown — document lines, not code.
            // A `~` is the Koru switch only at column 0 outside fences (second
            // char not `~`, space, or tab — `~~`/`~~~` are strikethrough and
            // tilde-fences). Everything else is a document line: blank lines,
            // `|`/`!` at top level (tables are prose — the sigils are only
            // structural inside a construct's extent, which the construct
            // parser consumes itself), `~~`, indented code. Koru regions end
            // at a blank line by Koru's own rules.
            if (self.is_kmd) {
                if (self.kmd_fence) |fence| {
                    if (kmdFenceClose(line, fence)) self.kmd_fence = null;
                    try self.appendHostLine(&items, line);
                    self.current += 1;
                    continue;
                }
                if (kmdFenceOpen(line)) |fence| {
                    self.kmd_fence = fence;
                    try self.appendHostLine(&items, line);
                    self.current += 1;
                    continue;
                }
                const is_switch = line.len > 1 and line[0] == '~' and
                    line[1] != '~' and line[1] != ' ' and line[1] != '\t';
                if (!is_switch) {
                    try self.appendHostLine(&items, line);
                    self.current += 1;
                    continue;
                }
                // Fall through: a column-0 `~` line is a Koru construct.
            }

            if (trimmed.len == 0) {
                self.current += 1;
                continue;
            }

            // `.k` files are pure Koru — no host lines, no `~` ceremony.
            if (self.is_k) {
                // Comments are the Koru parser's job here (no host backend to
                // forward them to).
                if (lexer.isCommentLine(line)) {
                    self.current += 1;
                    continue;
                }
                // `~` is the host->Koru switch; in a host-free file it is
                // meaningless. One way to write things — forbid it outright.
                if (trimmed[0] == '~') {
                    return self.fail(
                        .PARSE003,
                        self.current + 1,
                        lexer.getIndent(line) + 1,
                        "'~' is the host->Koru switch and has no meaning in a pure-Koru '.k' file — write the construct without it",
                        .{},
                    );
                }
                // Host declarations (Zig/JS) have no place in a pure-Koru file.
                // Catch the common ones explicitly so the failure names the
                // boundary at the offending line instead of mis-parsing into a
                // cryptic downstream validation error. The "no native constant"
                // gap this names is exactly the aspiration: a self-contained `.k`
                // program needs Koru-native constants/functions to exist.
                // NOTE: `const` is NOT here — it is a Koru keyword
                // (declarations.kz), not host syntax. It lowers per-target and
                // is legal in `.k`.
                // A visibility qualifier cannot decide the question by itself —
                // `pub` is legal Koru here (`pub tor`, `pub proc`). So strip it
                // and judge the DECLARATION KEYWORD underneath, or every
                // qualified spelling walks past a wall that lists only the bare
                // one and dies later as a host error naming compiler internals.
                const qualifier = lexer.afterPrefix(trimmed, "pub ");
                const decl_body = qualifier orelse trimmed;
                const host_decls = [_][]const u8{ "var ", "comptime ", "fn ", "inline fn ", "export fn ", "extern fn " };
                for (host_decls) |kw| {
                    if (std.mem.startsWith(u8, decl_body, kw)) {
                        return self.fail(
                            .PARSE003,
                            self.current + 1,
                            lexer.getIndent(line) + 1,
                            "host syntax '{s}{s}' is not valid in a pure-Koru '.k' file — constants, functions, and types live in a '.kz'/'.kjs' companion (Koru has no native constant/function declaration yet)",
                            .{ if (qualifier != null) "pub " else "", lexer.trim(kw) },
                        );
                    }
                }
                // Branch/continuation lines (`|`, `!`) belong to a construct and
                // are consumed by it; anything else at top level is a construct.
                // Synthesize the leading `~` the surface no longer writes so the
                // existing construct machinery runs unchanged.
                if (trimmed[0] != '|' and trimmed[0] != '!') {
                    try self.setSynthesizedLine(self.current, try std.fmt.allocPrint(self.allocator, "~{s}", .{trimmed}));
                    line = self.lines[self.current];
                    trimmed = lexer.trim(line);
                }
            }

            // `.k` synthesizes `~` on top-level constructs above. Every other
            // `.k*` file (`.kz`, `.kjs`, …) requires the author to write `~`
            // before each Koru construct — including imports (`~import`).

            if (lexer.startsWith(line, "~")) {
                // A `~` construct may consume lines a `/* */` comment block
                // was tracking — the block state cannot be trusted across it.
                self.comment_block_open = false;
                // Check if this is a module-level annotation: ~[annotation] on its own line
                const after_tilde = lexer.trim(trimmed[1..]);

                if (std.mem.startsWith(u8, after_tilde, "[")) {
                    // Parse annotation block (supports both inline ~[a|b] and vertical ~[\n-a\n-b\n])
                    const current_before = self.current;
                    const result = self.parseAnnotationBlock(after_tilde, self.current) catch |err| {
                        if (self.fail_fast) {
                            return err;
                        }
                        // Lenient mode: create error node and skip to next
                        // construct. The failed block scan ran the cursor to
                        // EOF looking for a `]`, so recovery must start again
                        // from the line that OPENED the block — otherwise there
                        // is nothing left to scan and every construct below the
                        // malformed annotation is dropped without a trace.
                        self.current = current_before;
                        const start_line = self.current;
                        self.recoverToNextConstruct();
                        const error_node = try self.createErrorNode(start_line, self.current);
                        try items.append(self.allocator, .{ .parse_error = error_node });
                        continue;
                    };
                    const used_vertical_syntax = (self.current != current_before);
                    // The block is about to be flattened into a synthetic inline
                    // line; park its prose so the declaration that comes out the
                    // other side can claim it.
                    self.stashProse(result.prose);

                    // If there's nothing after the closing bracket, check if the next line has a construct
                    if (result.remaining.len == 0) {
                        // Look ahead to see if the next line has a Koru construct
                        // For inline syntax, we need to look at the NEXT line (self.current + 1)
                        // For vertical syntax, self.current already points to the line after the ]
                        const next_line_idx = if (used_vertical_syntax) self.current else self.current + 1;
                        const has_construct_on_next_line = if (next_line_idx < self.lines.len) blk: {
                            const next_line = self.lines[next_line_idx];
                            const next_trimmed = lexer.trim(next_line);
                            // A line starting with `~` is a fresh switch into Koru mode,
                            // so it always begins a NEW construct. An annotation line can
                            // never attach forward onto it — the annotation is therefore
                            // module-level, and the `~`-line is parsed as its own item.
                            // (This is what keeps `~[strict]` above `~import` from collapsing
                            // into `~[strict]~import`, which produced a bogus PARSE003.)
                            // Annotations attach forward ONLY to continuation lines that do
                            // not re-enter Koru with `~` — e.g. `~[comptime|norun]` above a
                            // bare `pub event ...` / `proc ...` / `ns:flow(...)` line.
                            if (next_trimmed.len > 0 and next_trimmed[0] == '~') {
                                break :blk false;
                            }
                            // Check for flow call patterns: word.word:event(...) or word(...)
                            // But exclude comments and empty lines
                            if (next_trimmed.len == 0 or std.mem.startsWith(u8, next_trimmed, "//")) {
                                break :blk false;
                            }
                            // Look for identifier patterns (flow calls, event, proc, etc.)
                            // Simple heuristic: starts with letter or contains ( or : or event/proc keywords
                            const looks_like_construct =
                                std.mem.indexOf(u8, next_trimmed, "(") != null or
                                std.mem.indexOf(u8, next_trimmed, ":") != null or
                                std.mem.startsWith(u8, next_trimmed, "pub ") or
                                std.mem.startsWith(u8, next_trimmed, "tor ") or
                                std.mem.startsWith(u8, next_trimmed, "proc ") or
                                std.mem.startsWith(u8, next_trimmed, "part ") or
                                std.mem.startsWith(u8, next_trimmed, "~part ");
                            break :blk looks_like_construct;
                        } else false;

                        if (!has_construct_on_next_line) {
                            // It's a module-level annotation — no declaration to
                            // own the prose.
                            self.clearProse();
                            for (result.annotations) |ann| {
                                try module_annotations.append(self.allocator, try self.allocator.dupe(u8, ann));
                            }
                            self.freeParsedAnnotations(result.annotations);

                            // For inline syntax, advance to next line; for vertical, parseAnnotationBlock already did
                            if (!used_vertical_syntax) {
                                self.current += 1;
                            }
                            continue;
                        }

                        // There IS a construct on the next line - treat this as an item-level annotation
                        // The construct is on the next line, so synthesize ~[annotations]construct_text and parse it
                        const construct_line = self.lines[next_line_idx];
                        const construct_trimmed = lexer.trim(construct_line);
                        // Remove the leading ~ from the construct if present (for events/procs)
                        // For flow calls, there might be no ~
                        const construct_content = if (construct_trimmed.len > 0 and construct_trimmed[0] == '~')
                            if (construct_trimmed.len > 1) construct_trimmed[1..] else ""
                        else
                            construct_trimmed;

                        // Conditional import, annotation-block-above-construct
                        // form: the block's entries gate the import exactly as
                        // they would inline (they are the same entry list —
                        // bullets and pipes tokenize identically).
                        if (std.mem.startsWith(u8, construct_content, "import ")) {
                            self.clearProse(); // imports do not carry prose yet
                            const keep = try self.gateEntries(result.annotations, construct_content, next_line_idx, "import");
                            self.freeParsedAnnotations(result.annotations);
                            if (keep) {
                                // Re-enter the main loop on a plain ~import line.
                                const normalized_line = try std.fmt.allocPrint(self.allocator, "~{s}", .{construct_content});
                                try self.setSynthesizedLine(next_line_idx, normalized_line);
                                self.current = next_line_idx;
                            } else {
                                self.current = next_line_idx + 1;
                            }
                            continue;
                        }

                        // Conditional part, annotation-block form: the block's
                        // entries gate the sibling join itself (same vocabulary
                        // as the inline `~[entries]part` gate). Excluded means
                        // the tag was never declared — no KORU201 for a file
                        // that was never expected.
                        if (std.mem.startsWith(u8, construct_content, "part ")) {
                            self.clearProse();
                            const keep = try self.gateEntries(result.annotations, construct_content, next_line_idx, "part");
                            self.freeParsedAnnotations(result.annotations);
                            if (keep) {
                                self.current = next_line_idx;
                                try self.parsePartDecl(lexer.trim(construct_content["part ".len..]));
                            }
                            self.current = next_line_idx + 1;
                            continue;
                        }

                        // Build annotation string: [ann1|ann2|ann3]
                        var ann_str = try std.ArrayList(u8).initCapacity(self.allocator, 64);
                        defer ann_str.deinit(self.allocator);
                        try ann_str.append(self.allocator, '[');
                        for (result.annotations, 0..) |ann, i| {
                            if (i > 0) try ann_str.append(self.allocator, '|');
                            try ann_str.appendSlice(self.allocator, ann);
                        }
                        try ann_str.append(self.allocator, ']');

                        const synthetic_line = try std.fmt.allocPrint(self.allocator, "~{s}{s}", .{ ann_str.items, construct_content });
                        defer self.allocator.free(synthetic_line);

                        // Temporarily replace the next line with the synthetic line
                        const saved_line = self.lines[next_line_idx];
                        self.lines[next_line_idx] = synthetic_line;
                        const saved_current = self.current;
                        self.current = next_line_idx;

                        // Parse the Koru construct
                        const item = self.parseKoruConstruct() catch |err| {
                            self.lines[next_line_idx] = saved_line;
                            // Clean up annotations
                            self.freeParsedAnnotations(result.annotations);
                            if (self.fail_fast) {
                                return err;
                            }
                            // Ensure valid range for error node (start <= end)
                            const error_start = @min(saved_current, next_line_idx);
                            const error_end = @max(saved_current, next_line_idx) + 1;
                            const error_node = try self.createErrorNode(error_start, error_end);
                            try items.append(self.allocator, .{ .parse_error = error_node });
                            // Skip past BOTH the annotation line and the failed construct line to avoid infinite loop
                            // Use max in case parseKoruConstruct advanced self.current partway through a multi-line construct
                            self.current = @max(self.current, next_line_idx + 1);
                            continue;
                        };

                        // Clean up annotations
                        self.freeParsedAnnotations(result.annotations);

                        // Restore the original line
                        self.lines[next_line_idx] = saved_line;
                        try self.appendKeptItem(&items, item, next_line_idx);
                        continue;
                    }

                    // If there IS something after ], it's an item-level construct (event/proc/import).
                    //
                    // For vertical syntax, the construct text comes from result.remaining and we
                    // need to re-attach the annotations as ~[ann1|ann2|...]{construct} so the
                    // recursive parseKoruConstruct call sees them. Naively synthesizing
                    // ~{remaining} (as an earlier version did) silently dropped annotations on
                    // every vertical-block-with-construct-on-bracket-line, breaking 310_008's
                    // verify.sh and 310_040 in ways the compile-only regression runner missed.
                    //
                    // For inline syntax, the construct is on the SAME line as the original
                    // ~[a|b|c]construct, so we just fall through to normal parsing which sees
                    // the annotations directly in the source.
                    if (used_vertical_syntax) {
                        // Conditional import, vertical form with the construct
                        // on the close-bracket line (`]import app/x`): gate on
                        // the block's entries before any synthesis.
                        if (std.mem.startsWith(u8, result.remaining, "import ")) {
                            const line_with_bracket = self.current - 1;
                            self.clearProse(); // imports do not carry prose yet
                            const keep = try self.gateEntries(result.annotations, result.remaining, line_with_bracket, "import");
                            self.freeParsedAnnotations(result.annotations);
                            if (keep) {
                                // Re-enter the main loop on a plain import line —
                                // `.k` re-synthesizes the `~` itself, and its
                                // no-tilde wall refuses a synthesized one.
                                const normalized_line = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ if (self.is_k) "" else "~", result.remaining });
                                try self.setSynthesizedLine(line_with_bracket, normalized_line);
                                self.current = line_with_bracket;
                            }
                            continue;
                        }

                        // Conditional part, vertical close-bracket form —
                        // `]part macos`: the block's entries gate the join.
                        if (std.mem.startsWith(u8, result.remaining, "part ")) {
                            const line_with_bracket = self.current - 1;
                            self.clearProse();
                            const keep = try self.gateEntries(result.annotations, result.remaining, line_with_bracket, "part");
                            self.freeParsedAnnotations(result.annotations);
                            if (keep) {
                                self.current = line_with_bracket;
                                try self.parsePartDecl(lexer.trim(result.remaining["part ".len..]));
                                self.current = line_with_bracket + 1;
                            }
                            continue;
                        }

                        // Build annotation string: [ann1|ann2|ann3]
                        var ann_str = try std.ArrayList(u8).initCapacity(self.allocator, 64);
                        defer ann_str.deinit(self.allocator);
                        try ann_str.append(self.allocator, '[');
                        for (result.annotations, 0..) |ann, i| {
                            if (i > 0) try ann_str.append(self.allocator, '|');
                            try ann_str.appendSlice(self.allocator, ann);
                        }
                        try ann_str.append(self.allocator, ']');

                        // Now safe to free the parsed annotations — they're in ann_str
                        self.freeParsedAnnotations(result.annotations);

                        // Strip leading ~ from remaining if present (for events/procs); flow
                        // calls won't have one. Then synthesize ~[ann1|ann2|...]construct.
                        const remaining_no_tilde = if (result.remaining.len > 0 and result.remaining[0] == '~')
                            (if (result.remaining.len > 1) result.remaining[1..] else "")
                        else
                            result.remaining;

                        const synthetic_line = try std.fmt.allocPrint(
                            self.allocator,
                            "~{s}{s}",
                            .{ ann_str.items, remaining_no_tilde },
                        );
                        defer self.allocator.free(synthetic_line);

                        // Temporarily replace the line BEFORE current (which has the ]) with the synthetic line
                        const line_with_bracket = self.current - 1;
                        const saved_line = self.lines[line_with_bracket];
                        self.lines[line_with_bracket] = synthetic_line;
                        const saved_current = self.current;
                        self.current = line_with_bracket;

                        // Parse the Koru construct
                        const item = self.parseKoruConstruct() catch |err| {
                            self.lines[line_with_bracket] = saved_line;
                            self.current = saved_current;
                            if (self.fail_fast) {
                                return err;
                            }
                            const error_node = try self.createErrorNode(line_with_bracket, saved_current);
                            try items.append(self.allocator, .{ .parse_error = error_node });
                            continue;
                        };

                        // Restore the original line, but DON'T restore self.current!
                        // parseKoruConstruct advanced past the event and its branches, and we want to keep that
                        self.lines[line_with_bracket] = saved_line;
                        try self.appendKeptItem(&items, item, line_with_bracket);
                        continue;
                    } else {
                        // Inline: the construct is on the same line, so fall through to normal
                        // parsing which sees the original ~[a|b|c]construct text. Free the
                        // duplicate annotations parsed by parseAnnotationBlock — the normal path
                        // will re-parse them from the source line.
                        self.freeParsedAnnotations(result.annotations);
                    }
                }

                // Conditional imports, inline form: ~[entries]import — entries
                // evaluate through the shared annotation-entry vocabulary
                // (comptime_eval + provider chain), replacing the old
                // string-equality flag match whose only failure mode was
                // SILENT drop. Delimiting is findBlockClose (nesting- and
                // string-aware), so entries containing `]` never confuse the
                // gate.
                if (std.mem.startsWith(u8, after_tilde, "[")) {
                    if (annotation_parser.findBlockClose(after_tilde[1..])) |close_idx| {
                        const after_close = lexer.trim(after_tilde[1 + close_idx + 1 ..]);
                        const ann_str = after_tilde[1 .. 1 + close_idx];
                        if (std.mem.startsWith(u8, after_close, "import ")) {
                            const keep = try self.gateTextEntries(ann_str, after_close, "import");
                            if (!keep) {
                                self.current += 1;
                                continue;
                            }

                            // Kept — normalize "~[entries]import ..." to "~import ..."
                            const normalized_line = try std.fmt.allocPrint(self.allocator, "~{s}", .{after_close});
                            try self.setSynthesizedLine(self.current, normalized_line);
                        } else if (std.mem.startsWith(u8, after_close, "part ")) {
                            // Conditional part: `~[entries]part <tag>` gates the
                            // sibling-file join itself — the same entry vocabulary
                            // as the import gate. Excluded means the tag was never
                            // declared, so an absent part file is no KORU201.
                            const keep = try self.gateTextEntries(ann_str, after_close, "part");
                            if (keep) {
                                try self.parsePartDecl(lexer.trim(after_close["part ".len..]));
                            }
                            self.current += 1;
                            continue;
                        }
                    }
                }

                // Part declarations (`~part <tag>` — or the `.k`-synthesized
                // `part <tag>`): the declaration exists to make sibling-file
                // discovery LOUD. A part is not an Item — the loader consumes
                // it and merges the part files' items — so it is parsed here,
                // outside the construct dispatch, like module annotations.
                if (std.mem.startsWith(u8, after_tilde, "part ")) {
                    try self.parsePartDecl(lexer.trim(after_tilde[5..]));
                    self.current += 1;
                    continue;
                }

                // Otherwise, it's an item-level construct
                const start_line = self.current;
                const item = self.parseKoruConstruct() catch |err| {
                    // Always propagate fatal module errors (even in lenient mode)
                    if (err == error.UnknownImportAlias or err == error.ModuleNotFound) {
                        return err;
                    }
                    if (self.fail_fast) {
                        return err;
                    }
                    // Lenient mode: reset position and skip to next construct
                    // (parseKoruConstruct may have advanced self.current past EOF while looking for closing braces)
                    self.current = start_line;
                    self.recoverToNextConstruct();
                    const error_node = try self.createErrorNode(start_line, self.current);
                    try items.append(self.allocator, .{ .parse_error = error_node });
                    continue;
                };
                try self.appendKeptItem(&items, item, start_line);
            } else if (self.isStrayContinuationLine(line)) {
                // A `!` continuation glyph at top level continues nothing —
                // the same stray the `|` arm above it is. A pure `.k` has no
                // host lines, so every `!` there is stray; in `.kz`/`.kjs`
                // the Koru arm is `!` + space/tab/`?` (`! name`, `!?name`),
                // which `!=`/`!x()` host text never matches. Unclaimed, the
                // line passes through as host text and the author meets
                // `error: expected type expression, found '!'` in emitted
                // code for a line they wrote as Koru.
                //
                // Strays travel in runs: whatever severed the chain above
                // (usually a blank line — blank lines close a chain where a
                // comment does not) orphans every continuation line that
                // follows it, and each used to fire its own identical error
                // (measured: 308 of 326 corpus rows arrived in bursts ≥3).
                // One refusal names the whole orphan run; the hint says what
                // separated it from its head.
                const first_idx = self.current;
                // The run ends at the last stray-glyph line — trailing blanks
                // and comments don't extend the range (a file ending in a
                // newline leaves a phantom empty tail in self.lines).
                var scan = first_idx;
                var last_stray = first_idx;
                var strays: usize = 1;
                while (scan + 1 < self.lines.len) {
                    const nl = self.lines[scan + 1];
                    const nt = lexer.trim(nl);
                    if (nt.len == 0 or lexer.isCommentLine(nl)) {
                        scan += 1;
                        continue;
                    }
                    if (self.isStrayContinuationLine(nl)) {
                        scan += 1;
                        last_stray = scan;
                        strays += 1;
                        continue;
                    }
                    break;
                }
                // Walk back past blanks and comments for the line this run
                // could have continued, and whether a blank severed it.
                var prev_meaningful: ?usize = null;
                var saw_blank = false;
                var p = first_idx;
                while (p > 0) {
                    p -= 1;
                    const pl = self.lines[p];
                    const pt = lexer.trim(pl);
                    if (pt.len == 0) {
                        saw_blank = true;
                        continue;
                    }
                    if (lexer.isCommentLine(pl)) continue;
                    prev_meaningful = p;
                    break;
                }
                const glyph_hint: []const u8 = if (trimmed.len >= 2 and trimmed[0] == '|' and trimmed[1] == '>')
                    "a `|>` line chains onto the step directly above it"
                else if (trimmed[0] == '|')
                    "a `| name` line is a branch arm — it attaches to the call whose result it dispatches on"
                else
                    "a `! name` line is an obligation arm — it attaches to the construct directly above it";
                // self.lines is parser coordinates (injected prelude included) —
                // every number named in prose goes through userLine like the
                // caret does, or they disagree by the prelude's height.
                const prev_user: ?usize = if (prev_meaningful) |pm| blk: {
                    const u = self.reporter.userLine(pm + 1);
                    break :blk if (u == 0) null else u;
                } else null;
                // A stray `|>` sitting under an armed construct is almost
                // always a mis-indented continuation: chains resume at the
                // ARM column (`| then`, `| else`, `| done`), not the
                // `|> if` column — same column-scoping rule `| done`
                // follows. Walk up for the nearest arm marker before the
                // enclosing region ends and name the column + line, or the
                // generic chain text sends the author guessing.
                const arm_hint: ?struct { col: usize, line: usize } = blk: {
                    if (!(trimmed.len >= 2 and trimmed[0] == '|' and trimmed[1] == '>')) break :blk null;
                    if (saw_blank) break :blk null;
                    const stray_indent = lexer.getIndent(line);
                    var q = first_idx;
                    while (q > 0) {
                        q -= 1;
                        const ql = self.lines[q];
                        const qt = lexer.trim(ql);
                        if (qt.len == 0 or lexer.isCommentLine(ql)) continue;
                        const qi = lexer.getIndent(ql);
                        if (qi < stray_indent) break;
                        // The first `|`-arm marker above owns this region; if
                        // the stray sits at a different column, that column is
                        // where the continuation belongs.
                        if (qt[0] == '|' and (qt.len == 1 or qt[1] != '>')) {
                            if (qi != stray_indent) {
                                const qu = self.reporter.userLine(q + 1);
                                if (qu != 0) break :blk .{ .col = qi + 1, .line = qu };
                            }
                            break;
                        }
                    }
                    break :blk null;
                };
                const hint = if (prev_user == null)
                    try std.fmt.allocPrint(self.allocator, "{s} — there is no construct above to continue", .{glyph_hint})
                else if (saw_blank)
                    try std.fmt.allocPrint(self.allocator, "blank lines end a chain — the construct at line {d} cannot be continued across one. Remove the blank line, or start a new flow here. ({s})", .{ prev_user.?, glyph_hint })
                else if (arm_hint) |ah|
                    try std.fmt.allocPrint(self.allocator, "the construct at line {d} ended before this line — {s}. If this `|>` continues the armed construct above, re-indent it to the arm column ({d}, where `| then` / `| else` / `| done` sit — e.g. line {d}), not the `|>` column.", .{ prev_user.?, glyph_hint, ah.col, ah.line })
                else
                    try std.fmt.allocPrint(self.allocator, "the construct at line {d} ended before this line — {s}. Only comments may sit between a step and its continuation.", .{ prev_user.?, glyph_hint });
                if (strays > 1) {
                    try self.reporter.addErrorWithHint(
                        .KORU010,
                        first_idx + 1,
                        lexer.getIndent(line) + 1,
                        "{d} stray continuation lines without a Koru construct (lines {d}-{d})",
                        .{ strays, self.reporter.userLine(first_idx + 1), self.reporter.userLine(last_stray + 1) },
                        "{s}",
                        .{hint},
                    );
                } else {
                    try self.reporter.addErrorWithHint(
                        .KORU010,
                        first_idx + 1,
                        lexer.getIndent(line) + 1,
                        "stray continuation line without Koru construct",
                        .{},
                        "{s}",
                        .{hint},
                    );
                }
                self.current = scan + 1;
            } else {
                // Host-embedded `.k*` files: Koru module constructs require `~`.
                // Pure `.k` synthesizes it above; this catches bare Koru keywords
                // (import, event, proc, …) that skipped the switch — no import-only
                // special case.
                if (!self.is_k and looksLikeBareKoruModuleConstruct(trimmed)) {
                    return self.fail(
                        .PARSE003,
                        self.current + 1,
                        lexer.getIndent(line) + 1,
                        "Koru constructs in host-embedded files (`.kz`, `.kjs`, etc.) must start with `~` — the host→Koru switch",
                        .{},
                    );
                }
                // A bare `IDENT = ...` line in a host-embedded `.kz`/`.kjs`
                // where IDENT is a DECLARED EVENT in this module is a forgotten
                // `~` — the author means a flow implementation, not a host
                // constant. Without this, `outer = print.ln(...)` for a
                // declared `~tor outer { ... }` silently becomes a host line,
                // the event is "implemented" by a Zig const that is never
                // emitted, and the errors surface inscrutably downstream
                // (220_030, found 2026-09-06). Detect and say so.
                if (!self.is_k) {
                    var maybe_impl_ident: ?[]const u8 = null;
                    const eq_at = std.mem.indexOfScalar(u8, trimmed, '=');
                    if (eq_at != null and !lexer.startsWith(trimmed, "=")) {
                        var k: usize = 0;
                        while (k < eq_at.? and (std.ascii.isAlphanumeric(trimmed[k]) or trimmed[k] == '_' or trimmed[k] == '-')) : (k += 1) {}
                        if (k > 0 and k < eq_at.?) {
                            const ident = trimmed[0..k];
                            const after = lexer.trim(trimmed[k..eq_at.?]);
                            if (after.len == 0) maybe_impl_ident = ident;
                        }
                    }
                    if (maybe_impl_ident) |mi| {
                        const is_declared = self.registry.events.contains(mi);
                        if (is_declared) {
                            return self.fail(
                                .PARSE003,
                                self.current + 1,
                                lexer.getIndent(line) + 1,
                                "implementing the declared event '{s}' needs the host->Koru switch in a host-embedded file: write `~{s} = ...` (or `~tor {s} {{ ... }}` to declare it)", 
                                .{mi, mi, mi},
                            );
                        }
                    }
                }
                // `pub const Name = struct { ... }` gets a STRUCTURED parse:
                // a host_type_decl's fields are ast.Field, which is the only
                // surface where `module/path:Type` splits into module_path —
                // tor signatures get that split at parse; host lines are
                // verbatim bytes and their `domain/events:NoteRegionJSON`
                // would emit into Zig as-is. Structured fields also feed the
                // type-home backfill, so the referenced module is pulled into
                // emission (the piece a host-text spelling can never reach).
                // The lift only fires at host top level AND only when a
                // field actually carries a `module/path:Type` — a nested
                // one-liner or a plain host struct (fields spelled through
                // sibling aliases like `mem.Allocator` or `std`) falls
                // through to host_line passthrough unchanged (same bytes,
                // same behavior), as does anything the field grammar can't
                // read — methods, nested decls, defaults, phantoms.
                if (!self.is_k) {
                    if (try self.parseHostStructDecl()) |parsed| {
                        try items.append(self.allocator, .{ .host_type_decl = parsed.decl });
                        self.current = parsed.next;
                        continue;
                    }
                }
                // A `for (expr) |capture|` line reaching host passthrough is
                // the brace+capture loop spelling — not Koru (`for(expr)
                // ! each ... | done ...` chains) and never valid host code
                // at file top level. Refuse loudly with the legal shape
                // instead of leaking it verbatim into emitted Zig.
                if (self.forCaptureWithKoruBody(trimmed)) {
                    return self.failWithHint(
                        .PARSE001,
                        self.current,
                        lexer.getIndent(line),
                        "`for (...) |capture| {{ ... }}` is not a Koru construct — Koru's for is the chain form",
                        .{},
                        "write `for(expr)` then `! each binding` arms and a `| done` terminal, e.g. `for(xs, 0..) ! each x, i |> ... | done`. The `|capture| {{ body }}` spelling only exists inside `~proc|zig` host bodies.",
                        .{},
                    );
                }
                // Pass through host language line
                try self.appendHostLine(&items, line);
                self.current += 1;
            }
        }

        // A comment run at EOF has no following code line to flush it.
        try self.flushCommentBlock(&items);

        // KEBAB-CANONICAL: no parse-boundary normalization. Names stay
        // byte-for-byte as written through the whole pipeline; kebab -> snake
        // happens ONLY at emitter identifier-formation (writeBranchName and
        // friends). Quoted branch names (`…`/[…]) are just source encoding for
        // names — a name is a name; the pipeline never rewrites one.

        const parts_slice = try self.parts.toOwnedSlice(self.allocator);
        self.parts = .{ .items = &.{}, .capacity = 0 };
        self.registry_transferred = true;
        return ParseResult{
            .source_file = ast.Program{
                .items = try items.toOwnedSlice(self.allocator),
                .module_annotations = try module_annotations.toOwnedSlice(self.allocator),
                .main_module_name = try self.allocator.dupe(u8, self.module_name),
                .parts = parts_slice,
                .allocator = self.allocator,
            },
            .registry = self.registry,
        };
    }

    const AnnotationBlockResult = struct {
        annotations: [][]const u8, // Owned slice, caller must free individual strings and the slice
        /// Content after the closing ] (for inline syntax)
        /// For vertical syntax, this is always empty since ] is on its own line or line ending
        remaining: []const u8,
        /// The block's non-bullet lines — rationale addressed to the reader —
        /// trimmed and newline-joined. Owned by the caller when non-empty; always
        /// empty for inline blocks, which have no line to hold prose on.
        prose: []const u8 = "",
    };

    /// Hand a vertical block's prose to whichever declaration the block attaches
    /// to.
    ///
    /// An EMPTY prose never clears the stash, and that is load-bearing rather
    /// than sloppy: a vertical block is flattened into a synthetic
    /// `~[a|b]construct` line and fed back through the dispatcher, so the same
    /// block gets scanned a second time — inline, where prose cannot exist. If
    /// that second pass cleared the stash, no vertical block would ever reach
    /// its declaration. Blocks that end up owning no declaration clear it
    /// explicitly instead (`clearProse`).
    fn stashProse(self: *Parser, prose: []const u8) void {
        if (prose.len == 0) return;
        if (self.pending_prose.len > 0) self.allocator.free(self.pending_prose);
        self.pending_prose = prose;
    }

    /// Drop prose that turned out to have no declaration to attach to — a
    /// module-level annotation, a gated-out import, a block whose construct
    /// failed to parse. Without this the orphan would ride forward onto the next
    /// declaration built, which is worse than losing it.
    fn clearProse(self: *Parser) void {
        if (self.pending_prose.len > 0) self.allocator.free(self.pending_prose);
        self.pending_prose = "";
    }

    /// Take the stashed prose, transferring ownership to the caller. Empty when
    /// the declaration carried an inline block or none at all.
    fn takePendingProse(self: *Parser) []const u8 {
        const prose = self.pending_prose;
        self.pending_prose = "";
        return prose;
    }

    /// Markdown bullet markers — '-', '*', '+' all valid in a vertical
    /// annotation block. Each bullet line is one flag; non-bullet lines are
    /// prose, silently discarded.
    fn isBulletMarker(c: u8) bool {
        return c == '-' or c == '*' or c == '+';
    }

    /// Compiler marks (`@scope`, `@pass_ran(...)`, ...) are the internal
    /// pass-to-pass channel — passes stamp them, later passes honor them, and
    /// they ride the AST as `marks` fields. Surface `[...]` annotations are
    /// user input; an `@`-prefixed entry is a user asserting pass-produced
    /// state, so it is refused at every site annotations parse.
    fn refuseCompilerMark(self: *Parser, entry: []const u8, line: usize, col: usize) !void {
        if (entry.len > 0 and entry[0] == '@') {
            try self.reporter.addError(
                .PARSE012,
                line,
                col,
                "'{s}' is a compiler mark — `@` annotations are produced by compiler passes, not written in source.",
                .{entry},
            );
            return error.InvalidBinding;
        }
    }

    /// PARSE007 — refuse a `,` where annotations delimit on `|`.
    ///
    /// `~[default, depends_on(x)]` is not two annotations; it is one entry
    /// spelled `"default, depends_on(x)"` that matches nothing, so the block
    /// silently means less than it reads. That shape shipped in the stdlib's own
    /// default build steps and dropped a real dependency, which is the whole
    /// argument for failing loud here: the cost of the silence was two defects
    /// hidden for as long as they existed.
    ///
    /// `content` is the text BETWEEN the block's brackets. Every caller derives
    /// it by slicing `self.lines[line_idx]`, so the offending column is
    /// recoverable by offset — but some lines are synthesized (a vertical block
    /// is re-fed as `~[a|b]construct`), and a synthetic slice is not a subslice
    /// of the line it is reported against. The containment check is what keeps a
    /// caret from pointing at a column that does not exist; column 0 when it
    /// cannot be derived is honest, a fabricated offset is not.
    fn rejectInvalidAnnotationSeparator(self: *Parser, content: []const u8, line_idx: usize) !void {
        const bad = annotation_parser.findInvalidSeparator(content) orelse return;

        var column: usize = 0;
        if (line_idx < self.lines.len) {
            const line = self.lines[line_idx];
            const line_base = @intFromPtr(line.ptr);
            const content_base = @intFromPtr(content.ptr);
            if (content_base >= line_base and content_base + content.len <= line_base + line.len) {
                column = (content_base - line_base) + bad + 1; // 0-based offset → 1-based column
            }
        }

        const suggestion = try annotation_parser.suggestPipeSeparators(self.allocator, content);
        defer self.allocator.free(suggestion);

        try self.reporter.addErrorWithHint(
            .PARSE007,
            line_idx + 1,
            column,
            "invalid annotation separator ',' in '[{s}]' — annotations separate on '|'",
            .{content},
            "write '[{s}]'; a comma inside a call's argument list (depends_on(a, b)) is a different thing and stays legal",
            .{suggestion},
        );
        return error.InvalidAnnotationSeparator;
    }

    /// Parse annotation block supporting both inline and vertical syntax:
    /// - Inline: [a|b|c] on same line
    /// - Vertical: [\n-a\n-b\n-c\n] across multiple lines
    /// Returns annotations and content after ] (caller owns annotations)
    /// `opening_line_idx` is the ZERO-based index of the line the `~[` sits on —
    /// the same basis as `self.current`, which is what every caller derives it
    /// from. It becomes a 1-based line only at the reporter, like everywhere
    /// else in this file.
    fn parseAnnotationBlock(self: *Parser, content_with_bracket: []const u8, opening_line_idx: usize) !AnnotationBlockResult {
        var annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        errdefer {
            for (annotations.items) |ann| {
                self.allocator.free(ann);
            }
            annotations.deinit(self.allocator);
        }

        // Rationale prose accrues here as the block is scanned. Lines land
        // trimmed, so the canonical printer can re-indent them and a reparse
        // yields this exact buffer — that is what keeps the vertical form
        // round-trippable.
        var prose_buf = std.ArrayList(u8){};
        errdefer prose_buf.deinit(self.allocator);

        // Check if the block's closing ] is on the same line (inline syntax).
        // Nesting- and string-aware: entries like custom(foo[1]) or doc("a]b")
        // never close the block early, and pipes inside them never delimit.
        if (annotation_parser.findBlockClose(content_with_bracket[1..])) |rel_close| {
            // Inline syntax: [a|b|c]
            const close_bracket = rel_close + 1;
            const ann_str = content_with_bracket[1..close_bracket];
            try self.rejectInvalidAnnotationSeparator(ann_str, opening_line_idx);
            const entries = try annotation_parser.splitEntries(self.allocator, ann_str);
            defer self.allocator.free(entries);
            for (entries) |entry| {
                try self.refuseCompilerMark(entry, opening_line_idx + 1, close_bracket + 2);
                try annotations.append(self.allocator, try self.allocator.dupe(u8, entry));
            }
            const remaining = content_with_bracket[close_bracket + 1 ..];
            if (remaining.len > 0 and remaining[0] == '~') {
                return self.fail(.PARSE008, opening_line_idx + 1, close_bracket + 2, "a `~` after a closing `]` is a second switch — the `~[` already entered Koru; write the declaration directly after `]`", .{});
            }
            prose_buf.deinit(self.allocator); // inline blocks are one line: no room for prose
            return AnnotationBlockResult{
                .annotations = try annotations.toOwnedSlice(self.allocator),
                .remaining = remaining,
            };
        }

        // Vertical syntax: [\n-a\n-b\n]
        // The opening [ is at end of current line, advance to next line
        self.current += 1;

        while (self.current < self.lines.len) {
            const line = self.lines[self.current];
            const trimmed = lexer.trim(line);

            // Skip empty lines and comments
            if (trimmed.len == 0 or std.mem.startsWith(u8, trimmed, "//")) {
                self.current += 1;
                continue;
            }

            // Check if this line contains the block's closing ] — nesting- and
            // string-aware, so a bullet like `- custom(foo[1])` or prose
            // mentioning `tests[3]` never closes the block early.
            if (annotation_parser.findBlockClose(trimmed)) |bracket_idx| {
                // Found closing bracket
                // Check if there's a bullet annotation on this line before the ]
                if (trimmed.len > 0 and isBulletMarker(trimmed[0])) {
                    const bullet_content = lexer.trim(trimmed[1..bracket_idx]); // Skip the - and content after ]
                    if (bullet_content.len > 0) {
                        try self.rejectInvalidAnnotationSeparator(bullet_content, self.current);
                        const entries = try annotation_parser.splitEntries(self.allocator, bullet_content);
                        defer self.allocator.free(entries);
                        for (entries) |entry| {
                            try self.refuseCompilerMark(entry, self.current, bracket_idx + 2);
                            try annotations.append(self.allocator, try self.allocator.dupe(u8, entry));
                        }
                    }
                }
                const remaining = lexer.trim(trimmed[bracket_idx + 1 ..]); // Content after ]
                if (remaining.len > 0 and remaining[0] == '~') {
                    // `]~` is TWO switches from one block: the `~[` already
                    // entered Koru, so a construct after `]` needs no second
                    // tilde. Refuse it so the surface has exactly one
                    // spelling (`]pub tor`, never `]~pub tor`) — drift between
                    // two accepted spellings is how walls rot.
                    return self.fail(.PARSE008, self.current + 1, bracket_idx + 2, "a `~` after a closing `]` is a second switch — the `~[` already entered Koru; write the declaration directly after `]`", .{});
                }
                self.current += 1;
                return AnnotationBlockResult{
                    .annotations = try annotations.toOwnedSlice(self.allocator),
                    .remaining = remaining,
                    .prose = try prose_buf.toOwnedSlice(self.allocator),
                };
            }

            // Check if line starts with a markdown bullet marker (-, *, +)
            // — this is a flag entry. Anything else on its own line is prose,
            // captured onto the declaration as rationale. The annotation block is
            // a markdown buffer where bullets are canonical flags and prose is
            // human rationale. Discipline (why-not-what, no double-definitions)
            // is held in docs, not enforced by the parser.
            // Bullet content splits through the same tokenizer as inline
            // entries, so vertical and inline blocks produce identical lists.
            if (trimmed.len > 1 and isBulletMarker(trimmed[0]) and (trimmed[1] == ' ' or trimmed[1] == '\t')) {
                const bullet_content = lexer.trim(trimmed[1..]); // Skip the bullet marker
                if (bullet_content.len > 0) {
                    try self.rejectInvalidAnnotationSeparator(bullet_content, self.current);
                    const entries = try annotation_parser.splitEntries(self.allocator, bullet_content);
                    defer self.allocator.free(entries);
                    for (entries) |entry| {
                        try self.refuseCompilerMark(entry, self.current, 1);
                        try annotations.append(self.allocator, try self.allocator.dupe(u8, entry));
                    }
                }
                self.current += 1;
                continue;
            }

            // Prose line — the reader's half of the block. Stored trimmed and
            // newline-joined; the frontend never reads it, consumers do.
            if (prose_buf.items.len > 0) try prose_buf.append(self.allocator, '\n');
            try prose_buf.appendSlice(self.allocator, trimmed);
            self.current += 1;
            continue;
        }

        // Ran out of lines without finding ]. Blame the line that OPENED the
        // block — the scan ended at EOF, which is nowhere the author can act on.
        return self.fail(.PARSE003, opening_line_idx + 1, 1, "unclosed annotation bracket", .{});
    }

    /// Leading `[a|b]` annotation block on a declaration head: parses the
    /// block, stashes its trailing prose for the decl being built, dupes
    /// names into `annotations`, and returns the remaining text (the path
    /// start). No `[` means the input passes through as the path start.
    fn parseDeclAnnotations(
        self: *Parser,
        after_keyword: []const u8,
        annotations: *std.ArrayList([]const u8),
    ) ![]const u8 {
        const trimmed_after = lexer.trim(after_keyword);
        if (!std.mem.startsWith(u8, trimmed_after, "[")) return after_keyword;

        // Supports both inline tor[a|b] and vertical tor[\n-a\n-b\n].
        const result = try self.parseAnnotationBlock(trimmed_after, self.current - 1);
        defer self.freeParsedAnnotations(result.annotations);
        // Trailing vertical block (`tor foo[\n- tag\n prose\n]`): the prose
        // belongs to the declaration being built a few lines below.
        self.stashProse(result.prose);

        for (result.annotations) |ann| {
            try annotations.append(self.allocator, try self.allocator.dupe(u8, ann));
        }
        return lexer.trim(result.remaining);
    }

    /// True when `trimmed` begins a Koru module-level construct. Host-embedded
    /// files must prefix these with `~`; pure `.k` synthesizes `~` before parse.
    fn looksLikeBareKoruModuleConstruct(trimmed: []const u8) bool {
        const prefixes = [_][]const u8{
            "import ",
            "pub tor",
            "tor ",
            "proc ",
            "pub proc ",
            "part ",
        };
        for (prefixes) |prefix| {
            if (!std.mem.startsWith(u8, trimmed, prefix)) continue;
            // The keyword alone does not make it a construct: a host line may
            // start with one because a LOCAL is named after it — `part =
            // std.mem.trim(...)` assigns a variable, while `part name` declares
            // a part. No construct's first line carries `=` before its `{`, so
            // an earlier `=` means this is host code and the missing `~` is not
            // missing. (Found 2026-09-17: a Zig local named `part` in a `.kz`
            // fn was refused as an unmarked Koru construct, PARSE003.)
            const rest = std.mem.trimLeft(u8, trimmed[prefix.len..], " \t");
            const eq = std.mem.indexOfScalar(u8, rest, '=');
            if (eq) |at| {
                const brace = std.mem.indexOfScalar(u8, rest, '{');
                if (brace == null or at < brace.?) return false;
            }
            return true;
        }
        return false;
    }

    fn gateEnvMap(self: *Parser) ?*const std.process.EnvMap {
        if (self.gate_env_map == null) {
            self.gate_env_map = std.process.getEnvMap(self.allocator) catch null;
        }
        return if (self.gate_env_map) |*m| m else null;
    }

    fn activeCommand(self: *const Parser) ?[]const u8 {
        for (self.compiler_flags) |f| {
            if (std.mem.startsWith(u8, f, "command=")) return f["command=".len..];
        }
        return null;
    }

    /// The textual-entry half of the gate: split `[entries]` off the
    /// tilde-line and run them through `gateEntries` for the named
    /// construct. Owns the separator check and the entry slice's free.
    fn gateTextEntries(self: *Parser, ann_str: []const u8, construct_text: []const u8, kind: []const u8) !bool {
        try self.rejectInvalidAnnotationSeparator(ann_str, self.current);
        const entries = try annotation_parser.splitEntries(self.allocator, ann_str);
        defer self.allocator.free(entries);
        return self.gateEntries(entries, construct_text, self.current, kind);
    }

    /// Free a parsed annotation-block result — the entries and the slice.
    fn freeParsedAnnotations(self: *Parser, annotations: []const []const u8) void {
        for (annotations) |ann| self.allocator.free(ann);
        self.allocator.free(annotations);
    }

    /// The import gate — the first consumer of the annotation-entry
    /// vocabulary, and the one that IS the core language: it runs at parse
    /// time and decides what the AST contains. Its contract is therefore the
    /// strictest: every entry MUST evaluate (loud KORU150 otherwise — the
    /// same annotation that is legally inert on an event is an error on an
    /// import, because an inert entry here is silent gating). ANY truthy
    /// entry keeps the declaration; an excluded one gets a loud resolution
    /// report with each entry's verdict and provenance. `kind` names the
    /// gated construct ("import", "part") in diagnostics and reports.
    fn gateEntries(self: *Parser, entries: []const []const u8, construct_text: []const u8, report_line: usize, kind: []const u8) !bool {
        const provider = comptime_eval.Provider{
            .flags = self.compiler_flags,
            .env_map = self.gateEnvMap(),
            .command = self.activeCommand(),
        };
        var any_true = false;
        var report = try std.ArrayList(u8).initCapacity(self.allocator, 128);
        defer report.deinit(self.allocator);
        const w = report.writer(self.allocator);
        for (entries) |entry| {
            var diag: []const u8 = "";
            const res = comptime_eval.evalAnnotationEntryDiag(self.allocator, &provider, entry, &diag) catch {
                return self.fail(
                    .KORU150,
                    report_line + 1,
                    1,
                    "conditional {s}: the gate cannot evaluate entry `{s}` ({s}). Entries deciding AST membership must evaluate — the vocabulary is bare flag atoms, comparisons, and/or/not, and flag()/cflag()/env()/command()",
                    .{ kind, entry, diag },
                );
            };
            if (res.truthy) any_true = true;
            w.print("  `{s}` -> {s}", .{ entry, if (res.truthy) "true" else "false" }) catch return error.OutOfMemory;
            for (res.trace) |t| w.print("  [{s}]", .{t}) catch return error.OutOfMemory;
            w.print("\n", .{}) catch return error.OutOfMemory;
        }
        if (!any_true and self.report_gates) {
            std.debug.print("[{s} gate] {s}:{d}: `{s}` excluded — no entry true\n{s}", .{ kind, self.module_name, report_line + 1, construct_text, report.items });
        }
        return any_true;
    }

    /// True when an annotation entry is gate-SHAPED: it names a provider
    /// explicitly with a flag()/cflag()/env()/command() call. Everything
    /// else — bare atoms, comparisons (`version>=2.0`), discharge markers
    /// (`[!]`), other calls (`depends_on(x)`) — is an opaque marker entry
    /// and never decides AST membership (310_010: annotations are opaque
    /// strings; the parser does not parse inside them). Imports keep the
    /// wider rule (every entry gates) because imports carry no other
    /// annotation vocabulary; items do, so items demand the explicit head.
    /// `"..."` literals are skipped so a doc("use flag(x)") prose string
    /// does not read as a gate.
    pub fn isGateEntry(entry: []const u8) bool {
        const heads = [_][]const u8{ "flag", "cflag", "env", "command" };
        var in_string = false;
        var i: usize = 0;
        while (i < entry.len) {
            const c = entry[i];
            if (in_string) {
                if (c == '\\' and i + 1 < entry.len) {
                    i += 2;
                    continue;
                }
                if (c == '"') in_string = false;
                i += 1;
                continue;
            }
            if (c == '"') {
                in_string = true;
                i += 1;
                continue;
            }
            if (c == '(') {
                // Head is the identifier immediately before '(': it gates
                // only when it IS a gate head, whole and undotted — so
                // `myflag(` (head "myflag") and `x.flag(` (dotted) stay
                // inert markers. Compositions (`not flag(x)`,
                // `flag(a) && flag(b)`) gate through their head.
                var j = i;
                while (j > 0 and isGateWordChar(entry[j - 1])) : (j -= 1) {}
                const before_ok = j == 0 or (!isGateWordChar(entry[j - 1]) and entry[j - 1] != '.');
                if (before_ok) {
                    const head = entry[j..i];
                    for (heads) |h| {
                        if (std.mem.eql(u8, head, h)) return true;
                    }
                }
            }
            i += 1;
        }
        return false;
    }

    /// Word chars for the gate-entry head scan: letters, digits, `_`, `-`.
    /// `-` rides along so `my-flag(` scans as ONE head (never `flag`).
    pub fn isGateWordChar(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
    }

    /// The item gate — the import gate's evaluator applied to non-import
    /// items (flows including cross-module overrides, event/proc decls,
    /// immediate impls, taps). Only explicit provider heads gate
    /// (isGateEntry); every other entry rides along untouched, however
    /// comparison-shaped. No gate entries → keep. ANY truthy gate entry →
    /// keep. An excluded item gets the same loud verdict report as an
    /// excluded import, and an unevaluable gate entry is KORU150.
    fn gateItemEntries(self: *Parser, entries: []const []const u8, item_text: []const u8, report_line: usize) !bool {
        var gate_count: usize = 0;
        for (entries) |entry| {
            if (isGateEntry(entry)) gate_count += 1;
        }
        if (gate_count == 0) return true;
        // Expression parsing allocates a tree it never frees (deinit is a
        // deliberate no-op — see expression_parser.zig:129): gate
        // evaluations ride a scratch arena, in production and under test.
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const provider = comptime_eval.Provider{
            .flags = self.compiler_flags,
            .env_map = self.gateEnvMap(),
            .command = self.activeCommand(),
        };
        var any_true = false;
        var report = try std.ArrayList(u8).initCapacity(self.allocator, 128);
        defer report.deinit(self.allocator);
        const w = report.writer(self.allocator);
        for (entries) |entry| {
            if (!isGateEntry(entry)) continue;
            var diag: []const u8 = "";
            const res = comptime_eval.evalAnnotationEntryDiag(arena, &provider, entry, &diag) catch {
                return self.fail(
                    .KORU150,
                    report_line + 1,
                    1,
                    "conditional gate: the gate cannot evaluate entry `{s}` ({s}). Gate entries deciding AST membership must evaluate — name a provider explicitly: flag()/cflag()/env()/command()",
                    .{ entry, diag },
                );
            };
            if (res.truthy) any_true = true;
            w.print("  `{s}` -> {s}", .{ entry, if (res.truthy) "true" else "false" }) catch return error.OutOfMemory;
            for (res.trace) |t| w.print("  [{s}]", .{t}) catch return error.OutOfMemory;
            w.print("\n", .{}) catch return error.OutOfMemory;
        }
        if (!any_true and self.report_gates) {
            std.debug.print("[item gate] {s}:{d}: `{s}` excluded — no gate entry true\n{s}", .{ self.module_name, report_line + 1, item_text, report.items });
        }
        return any_true;
    }
    /// Item-gate hook for the parse() append points. flag.declare flows
    /// are never gated: the declaration is how --help discovers the flag,
    /// and gating it reintroduces the hole item gates exist to close (the
    /// module always imports; only the gated item drops).
    fn keepItem(self: *Parser, item: *const ast.Item, report_line: usize) !bool {
        const annotations: []const []const u8 = switch (item.*) {
            .flow => |*f| blk: {
                if (f.inv().path.segments.len == 2 and
                    std.mem.eql(u8, f.inv().path.segments[0], "flag") and
                    std.mem.eql(u8, f.inv().path.segments[1], "declare"))
                {
                    return true;
                }
                break :blk f.annotations;
            },
            .event_decl => |*e| e.annotations,
            .proc_decl => |*p| p.annotations,
            .immediate_impl => |*ii| ii.annotations,
            .event_tap => |*t| t.annotations,
            else => return true,
        };
        var gate_count: usize = 0;
        for (annotations) |entry| {
            if (isGateEntry(entry)) gate_count += 1;
        }
        if (gate_count == 0) return true;
        return try self.gateItemEntries(annotations, itemLabel(item), report_line);
    }

    /// Parse-loop append through the item gate. A dropped item is deinit'd —
    /// it arrived fully owned from parseKoruConstruct, and leaving it
    /// behind leaks (the leak the unit suite's allocator catches).
    fn appendKeptItem(self: *Parser, items: *std.ArrayList(ast.Item), item: ast.Item, report_line: usize) !void {
        if (try self.keepItem(&item, report_line)) {
            try items.append(self.allocator, item);
        } else {
            var dropped = item;
            dropped.deinit(self.allocator);
        }
    }

    /// One-line label for the item-gate report: the invoked/declared name.
    fn itemLabel(item: *const ast.Item) []const u8 {
        const segs: []const []const u8 = switch (item.*) {
            .flow => |*f| f.inv().path.segments,
            .event_decl => |*e| e.path.segments,
            .proc_decl => |*p| p.path.segments,
            .immediate_impl => |*ii| ii.event_path.segments,
            .event_tap => return "tap",
            else => return "item",
        };
        if (segs.len == 0) return "item";
        return segs[segs.len - 1];
    }

    /// Refuse EOF mid-construct — PARSE001 at the cursor, then bail.
    /// `msg` is the only per-site difference across the parse entries.
    fn expectNotEOF(self: *Parser, comptime msg: []const u8) !void {
        if (self.current >= self.lines.len) {
            try self.reporter.addError(.PARSE001, self.current, 0, msg, .{});
            return error.UnexpectedEOF;
        }
    }

    fn parseKoruConstruct(self: *Parser) !ast.Item {
        try self.expectNotEOF("unexpected end of file in parseKoruConstruct");

        const line = self.lines[self.current];
        const trimmed = lexer.trim(line);

        // Remove the ~ prefix
        const after_tilde = lexer.trim(trimmed[1..]);

        // Check for annotations first: ~[annotation]construct
        var annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        defer {
            for (annotations.items) |ann| {
                self.allocator.free(ann);
            }
            annotations.deinit(self.allocator);
        }

        var remaining = after_tilde;
        if (std.mem.startsWith(u8, after_tilde, "[")) {
            // Parse annotation block (supports both inline ~[a|b] and vertical ~[\n-a\n-b\n])
            const result = try self.parseAnnotationBlock(after_tilde, self.current);
            defer {
                self.freeParsedAnnotations(result.annotations);
            }
            self.stashProse(result.prose);

            for (result.annotations) |ann| {
                try annotations.append(self.allocator, try self.allocator.dupe(u8, ann));
            }

            remaining = lexer.trim(result.remaining);
        }

        // Now check for constructs
        if (lexer.startsWith(remaining, "pub tor")) {
            // Public event declaration with annotations
            return .{ .event_decl = try self.parseEventDeclWithAnnotations(true, annotations.items) };
        } else if (lexer.startsWith(remaining, "import ")) {
            // Note: Conditional imports (~[flag]import) are already filtered out
            // at a higher level in parse(), so if we reach here the import is allowed
            return .{ .import_decl = try self.parseImportDecl() };
        } else if (lexer.startsWith(remaining, "pub event ") or lexer.startsWith(remaining, "event ")) {
            // `event` is not a Koru keyword. Declarations are introduced with `tor`.
            return self.fail(
                .PARSE003,
                self.current + 1,
                1,
                "'event' is not a Koru keyword - a declaration is introduced with 'tor' (e.g. 'tor jump {{ how-high: i32 }}')",
                .{},
            );
        } else if (lexer.startsWith(remaining, "tor ")) {
            // Private event declaration with annotations
            return .{ .event_decl = try self.parseEventDeclWithAnnotations(false, annotations.items) };
        } else if (lexer.startsWith(remaining, "pub proc ") or lexer.startsWith(remaining, "pub ~proc")) {
            // pub proc is not valid - only events can be public
            // Also catch "pub ~proc" variant
            return self.fail(
                .PARSE003,
                self.current + 1,
                1,
                "'pub' is not valid on proc declarations - only events can be public",
                .{},
            );
        } else if (lexer.startsWith(remaining, "proc ")) {
            return .{ .proc_decl = try self.parseProcDeclWithAnnotations(annotations.items) };
        } else if (lexer.startsWith(after_tilde, "#")) {
            // New label anchor syntax or pre-invocation label
            return try self.parseLabelAnchor();
        } else if (lexer.startsWith(after_tilde, "@")) {
            // Old syntax - we'll deprecate this for standalone labels
            return .{ .label_decl = try self.parseLabelDecl() };
        } else if (hasSourceBlock(remaining)) {
            // Source block detected: ~event { ... } or ~event(args) { ... }
            // Source blocks are opaque - route to flow parsing BEFORE checking for =
            // This prevents `{ a = b }` from being misinterpreted as subflow impl
            const directive_line = self.current + 1;
            const flow = try self.parseFlow(annotations.items);
            // A `std/compiler:paths` block has to act HERE, mid-descent: parse and
            // resolve are one pass (parseImportDecl resolves inline), so an alias
            // declared for a later import must land before that import is read.
            // Unlike flag.declare, this cannot wait for a post-parse harvest.
            try self.applyPathsDirective(&flow, directive_line);
            // Same reason, same moment: a `std/vendor:bindings` block makes the
            // tree it pins importable, and the import may be the very next line.
            try self.applyVendorBindings(&flow, directive_line);
            return .{ .flow = flow };
        } else if (findTopLevelEquals(remaining) != null) {
            // Event implementation via subflow: ~event.name = ...
            // NOTE: This only matches = outside of source blocks (checked above)
            return try self.parseSubflowImpl(annotations.items);
        } else if (isBareReturnImpl(remaining)) {
            // `~event -> expr` : bare-return impl (the `->` twin of `=>`).
            return try self.parseSubflowImpl(annotations.items);
        } else if (std.mem.indexOfScalar(u8, remaining, '(') != null) {
            // It's an invocation with args
            return .{ .flow = try self.parseFlow(annotations.items) };
        } else {
            // Flow invocation without args
            return .{ .flow = try self.parseFlow(annotations.items) };
        }
    }

    fn parseEventInputShape(self: *Parser, event_line: []const u8, event_line_index: usize) !ast.Shape {
        const trimmed_line = lexer.trim(event_line);

        if (std.mem.indexOf(u8, trimmed_line, "{")) |brace_start| {
            return self.parseEventInputShapeFromLine(trimmed_line, brace_start);
        }

        return self.parseEventInputShapeFromFollowingLines(event_line_index);
    }

    fn parseEventInputShapeFromLine(self: *Parser, line: []const u8, brace_start: usize) !ast.Shape {
        const close_offset = blk: {
            var depth: i32 = 0;
            var i = brace_start;
            while (i < line.len) : (i += 1) {
                if (line[i] == '{') {
                    depth += 1;
                } else if (line[i] == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        break :blk i - brace_start;
                    }
                }
            }
            break :blk null;
        };

        if (close_offset) |off| {
            const content = lexer.trim(line[brace_start + 1 .. brace_start + off]);
            return self.parseShape(content);
        }

        var shape_content = try std.ArrayList(u8).initCapacity(self.allocator, 256);
        defer shape_content.deinit(self.allocator);

        const first_line_content = lexer.trim(line[brace_start + 1 ..]);
        if (first_line_content.len > 0) {
            try shape_content.appendSlice(self.allocator, first_line_content);
            try shape_content.append(self.allocator, ',');
        }

        var brace_depth: i32 = 1;
        const start_line = self.current;

        while (self.current < self.lines.len and brace_depth > 0) {
            const current_line = self.lines[self.current];
            self.current += 1;

            const trimmed = lexer.trim(current_line);
            if (trimmed.len == 0) continue;

            // Track braces properly, skipping those in strings/comments
            const closing_brace_idx = indexOfBraceClose(trimmed, &brace_depth);

            if (closing_brace_idx) |end_idx| {
                const final_content = lexer.trim(trimmed[0..end_idx]);
                if (final_content.len > 0) {
                    try shape_content.appendSlice(self.allocator, final_content);
                }
                // Text AFTER the closing `}` (a bare-return `-> T` suffix on
                // the close line) is the DECL's business, not the shape's —
                // stash it for parseEventDeclWithAnnotations. Dropping it
                // here silently ate `} -> SiteResult` return types.
                if (end_idx + 1 < trimmed.len) {
                    const tail = lexer.trim(trimmed[end_idx + 1 ..]);
                    if (tail.len > 0) {
                        self.multiline_shape_tail = tail;
                        // `self.current` was advanced past this line at the top
                        // of the loop, so it already IS the 1-based close line.
                        self.multiline_shape_tail_line = self.current;
                    }
                }
            } else if (brace_depth > 0) {
                try shape_content.appendSlice(self.allocator, trimmed);
                try shape_content.append(self.allocator, ',');
            }
        }

        if (brace_depth != 0) {
            return self.fail(
                .PARSE004,
                start_line,
                @intCast(brace_start + 1), // Convert to 1-based column
                "unmatched '{{' in tor shape",
                .{},
            );
        }

        return self.parseShape(shape_content.items);
    }

    fn parseEventInputShapeFromFollowingLines(self: *Parser, event_line_index: usize) !ast.Shape {
        const error_line = event_line_index + 1; // convert to 1-based for reporting
        while (self.current < self.lines.len) {
            const line = self.lines[self.current];
            const trimmed = lexer.trim(line);

            if (trimmed.len == 0 or std.mem.startsWith(u8, trimmed, "//")) {
                self.current += 1;
                continue;
            }

            if (lexer.isBranchContinuation(line)) {
                return self.fail(
                    .PARSE003,
                    error_line,
                    1,
                    "tor declaration missing input shape",
                    .{},
                );
            }

            if (std.mem.indexOf(u8, trimmed, "{")) |brace_start| {
                self.current += 1;
                return self.parseEventInputShapeFromLine(trimmed, brace_start);
            }

            return self.fail(
                .PARSE003,
                error_line,
                1,
                "tor declaration missing input shape",
                .{},
            );
        }

        return self.fail(
            .PARSE003,
            error_line,
            1,
            "tor declaration missing input shape",
            .{},
        );
    }

    /// A `|target` variant tag belongs on a `~proc`, never on the `~tor` that
    /// declares the contract: the tor names WHAT is done, the proc's variant
    /// names HOW and for which target. Without this wall `|` is not an
    /// identifier terminator, so `~tor compute|zig {}` mints a declaration
    /// literally named `compute|zig` that no `~proc compute|zig` and no
    /// `~compute()` call site can ever match — three spellings of one
    /// construct, and a frontend with nothing left to disagree with.
    ///
    /// Scoped to `~tor` on purpose. A proc's variant is split off before its
    /// name is validated, and a same-line branch (`~tor ping | ok`) is
    /// whitespace-separated, so neither reaches this check.
    fn rejectVariantTagOnTor(self: *Parser, raw: []const u8, line_index: usize) !void {
        var end: usize = 0;
        while (end < raw.len) : (end += 1) {
            const c = raw[end];
            if (c == '[' or c == '<' or c == '(' or c == '{' or c == ' ' or c == '\t') break;
        }
        const name_part = raw[0..end];
        const bar = std.mem.indexOfScalar(u8, name_part, '|') orelse return;
        return self.failWithHint(
            .PARSE003,
            line_index + 1,
            1,
            "'{s}' is a variant tag and has no meaning on a '~tor' — a tor declares WHAT is done, and only a '~proc' carries the '|target' that says how",
            .{name_part[bar..]},
            "declare '~tor {s}' and put the variant on its implementation: '~proc {s} {{ ... }}'",
            .{ name_part[0..bar], name_part },
        );
    }

    /// Reject `_` in a Koru NAME. Kebab `-` is the sole word separator for Koru
    /// names; `_` is reserved for digit separators in numeric literals (rule G4).
    /// We won't accept both spellings — a snake name must fail loudly. The check
    /// is on the BARE name only (it stops at a generic `[`, phantom `<`, paren,
    /// brace, or whitespace) so type params and phantom states are unaffected.
    /// Runs on the RAW source name, before kebab→snake normalization.
    fn rejectSnakeName(self: *Parser, raw: []const u8, line_index: usize, kind: []const u8) !void {
        var end: usize = 0;
        while (end < raw.len) : (end += 1) {
            const c = raw[end];
            if (c == '[' or c == '<' or c == '(' or c == '{' or c == ' ' or c == '\t') break;
        }
        const name_part = raw[0..end];
        // Leading-underscore names (`__compiler_marker`, `_internal`) are the
        // reserved compiler-internal convention — kebab cannot express them
        // (a name can't start with `-`), so they are exempt from the rule.
        if (name_part.len > 0 and name_part[0] == '_') return;
        if (std.mem.indexOfScalar(u8, name_part, '_') != null) {
            return self.fail(
                .KORU034,
                line_index + 1,
                1,
                "'_' is not allowed in a Koru {s} name '{s}' — use '-' for word separation ('_' is reserved for digit separators)",
                .{ kind, name_part },
            );
        }
    }

    /// Reject a leading underscore in a BINDING position (< not bare `_`).
    /// Bare `_` is the discard primitive and stays legal; `_auto_N`, `__koru_*`,
    /// `__thread*` are compiler synthetics minted post-parse and never reach
    /// here. A user-written `_blah` at a binding slot is neither a discard nor a
    /// real name — nothing `| err _blah |>` does that `| err _ |>` does not — and
    /// it dodges the unused-binding wall (flow_checker treats any `_`-prefixed
    /// binding as discard). Reject with the same KORU034 snake-name rule.
    fn rejectLeadingUnderscoreBinding(self: *Parser, name: []const u8, line_index: usize, kind: []const u8) !void {
        if (name.len > 1 and name[0] == '_') {
            return self.fail(
                .KORU034,
                line_index,
                1,
                "'_' is not allowed in a Koru {s} name '{s}' — use '-' for word separation ('_' is reserved for digit separators)",
                .{ kind, name },
            );
        }
    }

    /// A declaration's name must be one its use sites can spell. The decl head
    /// hands the parser raw text up to `{`/`=`/`->`, so `evil(x)` or
    /// `has space` reach the path parser AS the name — registering a
    /// tor/proc/impl under a name no call, override, or jump can write. The
    /// mismatch surfaces later and sideways: 'unknown tor' lands on a caller
    /// that spelled the name correctly, or 'proc without matching event'
    /// names the wrong side. Each `.`-separated segment is an identifier (with
    /// an optional `[…]` marker tail), or the transform-glob `*`; the `m:name`
    /// qualifier is legal only on the impl side (`~proc m:name` serves a
    /// contract where it lives), and each of its `.`-separated pieces is an
    /// identifier too.
    /// One `.`-separated piece of a declaration name: an identifier, the
    /// transform-glob `*`, or an identifier carrying a bracketed tail —
    /// `close[!]` (the auto-discharge marker) and `name[T:u32]` (generic
    /// params) are name spellings a call site can write back.
    fn isSpellableNameSegment(seg: []const u8) bool {
        if (std.mem.eql(u8, seg, "*")) return true;
        const base = if (std.mem.indexOfScalar(u8, seg, '[')) |b| seg[0..b] else seg;
        if (!isValidIdentifier(base)) return false;
        // A bracket tail must be nonempty, closed, and run to the segment end.
        if (std.mem.indexOfScalar(u8, seg, '[')) |b| {
            if (seg.len < b + 3 or seg[seg.len - 1] != ']') return false;
        }
        return true;
    }

    fn rejectUnspellableDeclName(self: *Parser, line_index: usize, path: ast.DottedPath, kind: []const u8, qualifier_ok: bool) !void {
        const decl_line = self.lines[line_index];
        for (path.segments) |seg| {
            if (isSpellableNameSegment(seg)) continue;
            const col = if (std.mem.indexOf(u8, decl_line, seg)) |i| i + 1 else lexer.getIndent(decl_line) + 1;
            return self.fail(
                .PARSE003,
                line_index + 1,
                col,
                "{s} name '{s}' is not one a call site can spell — each '.'-separated piece is an identifier (or '*' for a transform glob)",
                .{ kind, seg },
            );
        }
        if (path.module_qualifier) |q| {
            if (!qualifier_ok) {
                const col = if (std.mem.indexOf(u8, decl_line, q)) |i| i + 1 else lexer.getIndent(decl_line) + 1;
                return self.fail(
                    .PARSE003,
                    line_index + 1,
                    col,
                    "a {s} is declared in its own module — '{s}:name' is the impl side's spelling ('~proc {s}:name' serves a contract where it lives)",
                    .{ kind, q, q },
                );
            }
            var it = std.mem.splitScalar(u8, q, '.');
            while (it.next()) |piece| {
                if (isValidIdentifier(piece)) continue;
                const col = if (std.mem.indexOf(u8, decl_line, piece)) |i| i + 1 else lexer.getIndent(decl_line) + 1;
                return self.fail(
                    .PARSE003,
                    line_index + 1,
                    col,
                    "module qualifier '{s}' on a {s} name is not one a call site can spell — each '.'-separated piece is an identifier",
                    .{ q, kind },
                );
            }
        }
    }

    /// Reject `.` used as a NAMESPACE separator. `/` is the sole namespace
    /// separator (matching the import string + filesystem); `.` is member access
    /// AFTER the `:` pivot. So a `.` in the module-qualifier (the part before the
    /// top-level `:`) is the old dot-namespace form and must fail loudly. Member
    /// dots after `:` (`std/io:print.ln`) and qualifier-less local paths
    /// (`read.ln`) are unaffected.
    fn rejectDotNamespace(self: *Parser, raw: []const u8, line_index: usize) !void {
        // The namespace qualifier is the part before the qualifier `:`, which
        // always precedes the call's opening `(` (args) or `{` (source block).
        // A `:` AFTER `(`/`{` is an arg key or source-block field — never a
        // qualifier — and its preceding text may legitimately contain `.`
        // (e.g. `fail { r.score, reason: .. }`). Restrict the scan to the head.
        const limit = std.mem.indexOfAny(u8, raw, "({") orelse raw.len;
        const head = raw[0..limit];
        const colon = lexer.findModuleQualifierColon(head) orelse return; // no qualifier
        const qualifier = head[0..colon];
        if (std.mem.indexOfScalar(u8, qualifier, '.') != null) {
            return self.fail(
                .KORU035,
                line_index + 1,
                1,
                "'.' is not a namespace separator in '{s}' — use '/' (e.g. 'std/io:...', not 'std.io:...'). '.' is member access after ':'.",
                .{qualifier},
            );
        }
    }

    fn parseEventDeclWithAnnotations(self: *Parser, is_public: bool, annotations: [][]const u8) !ast.EventDecl {
        try self.expectNotEOF("unexpected end of file while parsing tor declaration");

        const line = self.lines[self.current];
        self.current += 1;
        const event_line_index = self.current - 1;

        // Parse: ~[annotations]pub event <path> { <fields> } or ~[annotations]event <path> { <fields> }
        const trimmed = lexer.trim(line);
        const after_tilde = lexer.trim(trimmed[1..]); // Skip ~

        // Skip past annotations if present (both inline and vertical syntax)
        var remaining = after_tilde;
        if (std.mem.startsWith(u8, after_tilde, "[")) {
            const result = try self.parseAnnotationBlock(after_tilde, self.current - 1);
            defer {
                self.freeParsedAnnotations(result.annotations);
            }
            // We don't need the annotations, just skip past them — but this
            // re-scan is the only place the prose survives when the block was
            // written directly above the construct, so it is stashed here.
            self.stashProse(result.prose);
            remaining = lexer.trim(result.remaining);
        }

        // Strip the tor keyword (with optional pub prefix)
        const after_event = if (lexer.afterPrefix(remaining, "pub tor")) |ae|
            ae
        else if (lexer.afterPrefix(remaining, "tor")) |ae|
            ae
        else {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed tor declaration",
                .{},
            );
        };

        // Split a top-level `-> T` return suffix off the decl line BEFORE path /
        // shape / same-line-branch parsing, so none of them see the return arrow.
        const trimmed_after_event_raw = lexer.trim(after_event);
        const return_split = try splitTrailingReturnArrow(self, trimmed_after_event_raw, event_line_index + 1);
        var return_type = return_split.return_type;
        var return_phantom = return_split.return_phantom;
        errdefer {
            if (return_type) |rt| self.allocator.free(rt);
            if (return_phantom) |rp| self.allocator.free(rp);
        }
        const trimmed_after_event = return_split.head;
        const brace_idx_opt = std.mem.indexOf(u8, trimmed_after_event, "{");
        const parsed_path_str = if (brace_idx_opt) |idx|
            lexer.trim(trimmed_after_event[0..idx])
        else
            trimmed_after_event;

        if (parsed_path_str.len == 0) {
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "tor declaration missing name",
                .{},
            );
        }

        try self.rejectVariantTagOnTor(parsed_path_str, event_line_index);
        try self.rejectSnakeName(parsed_path_str, event_line_index, "tor");
        var path = try lexer.parseQualifiedPath(self.allocator, parsed_path_str, ast);
        errdefer path.deinit(self.allocator);
        try self.rejectUnspellableDeclName(event_line_index, path, "tor", false);
        log_debug("PARSER parseEventDeclWithAnnotations: Just parsed event path: module={s} segments=", .{if (path.module_qualifier) |m| m else "null"});
        for (path.segments) |s| log_debug("{s}.", .{s});
        log_debug("\n", .{});

        const shape_source = if (brace_idx_opt) |idx|
            trimmed_after_event[idx..]
        else
            "";
        var input = try self.parseEventInputShape(shape_source, event_line_index);
        errdefer input.deinit(self.allocator);

        // A MULTI-LINE shape's closing line may carry the bare-return suffix
        // (`} -> SiteResult`); the shape parser stashes it. Anything else
        // after the close is a loud error — the pre-fix behavior silently
        // dropped it, which ate return types without a trace.
        if (self.multiline_shape_tail) |tail| {
            self.multiline_shape_tail = null;
            const tail_line = self.multiline_shape_tail_line;
            self.multiline_shape_tail_line = 0;
            if (return_type == null and std.mem.startsWith(u8, tail, "->")) {
                const tail_split = try splitTrailingReturnArrow(self, tail, tail_line);
                return_type = tail_split.return_type;
                return_phantom = tail_split.return_phantom;
            } else {
                return self.fail(
                    .PARSE003,
                    tail_line,
                    1,
                    "unexpected content after the closing '}}' of a multi-line tor shape: '{s}' (only a bare return `-> T` may follow)",
                    .{tail},
                );
            }
        }

        try finishOpenReturnType(self, &return_type, event_line_index + 1);

        // Parse branches (both same-line and continuation lines)
        var branches = try std.ArrayList(ast.Branch).initCapacity(self.allocator, 8);
        errdefer {
            for (branches.items) |*branch| {
                branch.deinit(self.allocator);
            }
            branches.deinit(self.allocator);
        }

        // Check for trailing annotations on the event (e.g., ~event foo() [annotation])
        // These can be on the same line as the closing brace of the input shape
        var trailing_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 0);
        defer {
            for (trailing_annotations.items) |ann| self.allocator.free(ann);
            trailing_annotations.deinit(self.allocator);
        }

        // First, check same-line branches and trailing annotations
        if (brace_idx_opt) |brace_idx| {
            // Find where the input shape ends in trimmed_after_event
            const shape_end_opt = blk: {
                var depth: i32 = 0;
                var i = brace_idx;
                while (i < trimmed_after_event.len) : (i += 1) {
                    if (trimmed_after_event[i] == '{') {
                        depth += 1;
                    } else if (trimmed_after_event[i] == '}') {
                        depth -= 1;
                        if (depth == 0) {
                            break :blk i + 1;
                        }
                    }
                }
                break :blk null;
            };

            if (shape_end_opt) |shape_end| {
                var branch_content = lexer.trim(trimmed_after_event[shape_end..]);

                // Check for trailing annotations before branches
                if (try self.collectBracketAnnotations(branch_content, event_line_index + 1, shape_end + 1, "tor", &trailing_annotations)) |rest| {
                    branch_content = lexer.trim(rest);
                }

                // Parse all branches on this line (separated by |)
                while (branch_content.len > 0 and branch_content[0] == '|') {
                    // Skip the | separator
                    branch_content = lexer.trim(branch_content[1..]);
                    if (branch_content.len == 0) break;

                    // Deferred branch decl (`| &<branch>`) — REMOVED (retired
                    // 2026-07-15, frag-deferred-deref-repudiated). Rejected loudly
                    // so the old form fails at compile time; the AST variant and
                    // `is_deferred` flag are gone.
                    if (lexer.startsWith(branch_content, "&")) {
                        return self.fail(
                            .PARSE003,
                            event_line_index + 1,
                            1,
                            "deferred branch `| &<branch>` was removed — the deferred/deref mechanism is retired. Declare the call site with a required effect-branch instead.",
                            .{},
                        );
                    }

                    // Check for ?! prefix (panic branch) before ? (optional).
                    // `?!` is ONE marker: omit handler => synthesized @panic(...)
                    // (UNSAFE to ignore). Not `?` (optional) + `!` (effect).
                    var is_panic = false;
                    var is_optional = false;
                    if (lexer.startsWith(branch_content, "?!")) {
                        is_panic = true;
                        branch_content = lexer.trim(branch_content[2..]);
                    } else if (lexer.startsWith(branch_content, "?")) {
                        is_optional = true;
                        branch_content = lexer.trim(branch_content[1..]);
                    }

                    // Find branch name (everything before {)
                    const branch_brace_idx = std.mem.indexOf(u8, branch_content, "{");
                    if (branch_brace_idx == null) {
                        // Identity / payloadless / wildcard single-line branch,
                        // mirroring parseBranch's no-brace path so the compact
                        // form `tor x {} | ok i64 | bad string` reads on one line.
                        //
                        // `|` cannot appear inside a type, so the next top-level
                        // `|` cleanly ends this branch's payload.
                        var branch_end: usize = branch_content.len;
                        for (branch_content, 0..) |c, i| {
                            if (c == '|') {
                                branch_end = i;
                                break;
                            }
                        }
                        const head = branch_content[0..branch_end];

                        // The branch name is the leading identifier token; the
                        // rest, trimmed, is the identity type. `-` is legal kebab
                        // name-glue, so it is part of the name, not of a type.
                        var name_end: usize = 0;
                        while (name_end < head.len and
                            (std.ascii.isAlphanumeric(head[name_end]) or
                                head[name_end] == '_' or head[name_end] == '-'))
                        {
                            name_end += 1;
                        }
                        if (name_end == 0) {
                            return self.fail(
                                .PARSE003,
                                event_line_index + 1,
                                1,
                                "branch missing name",
                                .{},
                            );
                        }
                        const branch_name = head[0..name_end];
                        try self.rejectSnakeName(branch_name, event_line_index, "branch");

                        const type_str = lexer.trim(head[name_end..]);

                        var payload: ast.Shape = undefined;
                        if (type_str.len == 0) {
                            // Payloadless: `| done`
                            payload = ast.Shape{ .fields = &.{} };
                        } else if (std.mem.eql(u8, type_str, "*")) {
                            // Wildcard: `| c *`
                            payload = ast.Shape{ .fields = &.{}, .is_wildcard = true };
                        } else {
                            // A `= <expr>` tail is a field default with no
                            // field — the emitted union drops it (PARSE011).
                            try self.rejectIdentityBranchDefault(type_str, event_line_index + 1, 1, branch_name);
                            // Identity: `| ok i64`. Synthesize a braced single-field
                            // record so parseBranchPayloadShape reuses the exact type
                            // grammar (phantom, module-qualified, pointer prefixes) as
                            // a braced payload — the __type_ref sentinel keeps it
                            // identity downstream.
                            const synth = try std.fmt.allocPrint(self.allocator, "{{ __type_ref: {s} }}", .{type_str});
                            defer self.allocator.free(synth);
                            payload = try self.parseBranchPayloadShape(synth);
                        }

                        // Check for duplicate branch names
                        for (branches.items) |existing| {
                            if (std.mem.eql(u8, existing.name, branch_name)) {
                                return self.fail(
                                    .PARSE003,
                                    event_line_index + 1,
                                    1,
                                    "duplicate branch name '{s}'",
                                    .{branch_name},
                                );
                            }
                        }

                        try branches.append(self.allocator, ast.Branch{
                            .name = try self.allocator.dupe(u8, branch_name),
                            .payload = payload,
                            .is_optional = is_optional,
                            .is_panic = is_panic,
                        });

                        // Move past this branch; the loop re-checks for the next `|`.
                        branch_content = lexer.trim(branch_content[branch_end..]);
                        continue;
                    }

                    const branch_name = lexer.trim(branch_content[0..branch_brace_idx.?]);
                    try self.rejectSnakeName(branch_name, event_line_index, "branch");

                    // Find the matching closing brace for the payload
                    const payload_end = blk: {
                        var depth: i32 = 0;
                        var i: usize = branch_brace_idx.?;
                        while (i < branch_content.len) : (i += 1) {
                            if (branch_content[i] == '{') {
                                depth += 1;
                            } else if (branch_content[i] == '}') {
                                depth -= 1;
                                if (depth == 0) {
                                    break :blk i + 1;
                                }
                            }
                        }
                        break :blk branch_content.len;
                    };

                    // Parse the payload shape
                    const payload_str = branch_content[branch_brace_idx.?..payload_end];
                    const payload = try self.parseBranchPayloadShape(payload_str);

                    // Check for duplicate branch names
                    for (branches.items) |existing| {
                        if (std.mem.eql(u8, existing.name, branch_name)) {
                            return self.fail(
                                .PARSE003,
                                event_line_index + 1,
                                1,
                                "duplicate branch name '{s}'",
                                .{branch_name},
                            );
                        }
                    }

                    const branch = ast.Branch{
                        .name = try self.allocator.dupe(u8, branch_name),
                        .payload = payload,
                        .is_optional = is_optional,
                        .is_panic = is_panic,
                    };

                    try branches.append(self.allocator, branch);

                    // Move past this branch to check for more
                    branch_content = lexer.trim(branch_content[payload_end..]);
                }
            }
        } else {
            // Multi-line or complex shape - self.current should be at the line after }
            // Check for trailing annotations on the line containing the closing brace
            const last_shape_line = self.lines[self.current - 1];
            if (std.mem.lastIndexOf(u8, last_shape_line, "}")) |close_idx| {
                const after_brace = lexer.trim(last_shape_line[close_idx + 1 ..]);
                _ = try self.collectBracketAnnotations(after_brace, self.current, close_idx + 1, "tor", &trailing_annotations);
            }
        }

        // Then check for continuation lines (multi-line branch syntax)
        try self.parseTrailingBranches(&branches);

        // Check if this is an implicit flow event
        const is_implicit_flow = self.checkImplicitFlowEvent(&input);

        // `Expression`/`Source` params do NOT imply `[comptime]`. Representation
        // (a captured source string) and timing (when the event runs) are
        // orthogonal axes: an `Expression` is just another way to pass a string,
        // and it can survive to runtime the same way it survives comptime. The
        // old auto-stamp coupled them, which wrongly flipped runtime-emitting
        // keyword templates (`~if`/`~for`) to pure-comptime and filtered their
        // lowered code out of the runtime module. Comptime is now EXPLICIT: an
        // event is comptime-only iff it carries `[comptime]` in its annotations.
        // Combined annotations (passed-in + trailing)
        var all_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 0);
        defer all_annotations.deinit(self.allocator);

        for (annotations) |ann| {
            try all_annotations.append(self.allocator, ann);
        }
        for (trailing_annotations.items) |ann| {
            try all_annotations.append(self.allocator, ann);
        }

        // Validate: [keyword] requires pub
        for (all_annotations.items) |ann| {
            if (std.mem.eql(u8, ann, "keyword")) {
                if (!is_public) {
                    return self.fail(
                        .PARSE003,
                        event_line_index + 1,
                        1,
                        "[keyword] annotation requires 'pub' - only public events can be keywords",
                        .{},
                    );
                }
                break;
            }
        }

        // Reject single void-returning TERMINAL branch: a lone `| branch` with no
        // payload carries nothing and is redundant — use a void event (0 branches).
        // This is a CONTINUATION (`|`) rule only. An EFFECT (`!`) arm is a yield
        // point that MULTIFIRES (the "heartbeat" — `! beat` fires 0..N per proc
        // run), so a lone payloadless effect arm is NOT redundant and is allowed
        // (ruled 2026-06-27; pinned by 400_152). Effect branches allow
        // {0, one payloadless arm, many}; terminal branches do not.
        if (branches.items.len == 1 and branches.items[0].kind == .terminal and branches.items[0].payload.fields.len == 0 and !branches.items[0].payload.is_wildcard) {
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "single branch '{s}' with no payload is redundant - remove it to make this a void tor (no branches)",
                .{branches.items[0].name},
            );
        }

        // Reject single PAYLOAD-carrying TERMINAL branch (210_131, the
        // single-return form): a lone `| value T` lowers to a one-variant tag
        // union — a tag plus double data movement for a value with exactly ONE
        // shape. One branch is never the right shape: zero outputs => void
        // event, one output => a bare return `-> T`, two-or-more => a real
        // tagged union. Panic (`| ?!`) lone branches are not value returns and
        // stay legal.
        //
        // WILDCARD EXEMPTION: a lone `| c *` is NOT a one-variant union. The `*`
        // is a declaration-time signal that this branch is filled by N guarded
        // dispatch arms at the use site (the `~cond` shape — `cond(x) | c b when
        // g -> v …`), inherently multi-way, never a single shape. This mirrors
        // the payloadless sibling above, which already exempts `!is_wildcard`.
        if (branches.items.len == 1 and branches.items[0].kind == .terminal and
            !branches.items[0].is_panic and
            branches.items[0].payload.fields.len > 0)
        {
            // THE REFUSAL NAMES THE SHAPE IT WANTS INSTEAD.
            //
            // For a multi-field payload the replacement is an anonymous record
            // return — `-> { status: string, body: string }` — which is the
            // representation this rule is about, spelled directly. A single
            // outcome does not get a name: the tor's own name already says what
            // it produces, and a second word for the same thing is one more
            // spelling to keep in agreement with nothing.
            //
            // Briefly (2026-08-08, b8570de5) a lone named branch was accepted and
            // rewritten into that bare return, so `response { … }` was a
            // constructor for it. Reverted here: it bought a synonym and cost a
            // second construction path through five emitters.
            var shape: std.ArrayList(u8) = .empty;
            defer shape.deinit(self.allocator);
            if (branches.items[0].payload.fields.len == 1) {
                try shape.appendSlice(self.allocator, branches.items[0].payload.fields[0].type);
            } else {
                try shape.appendSlice(self.allocator, "{ ");
                for (branches.items[0].payload.fields, 0..) |f, i| {
                    if (i > 0) try shape.appendSlice(self.allocator, ", ");
                    try shape.appendSlice(self.allocator, f.name);
                    try shape.appendSlice(self.allocator, ": ");
                    try shape.appendSlice(self.allocator, f.type);
                }
                try shape.appendSlice(self.allocator, " }");
            }
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "single continuation branch '{s}' carrying a payload is a one-variant tag union — declare the single output as a bare return instead: `-> {s}`",
                .{ branches.items[0].name, shape.items },
            );
        }

        // Braced single-field payload (`| ok { c: i32 }`) → collapse the redundant
        // braces to identity (`| ok i32`). This is the multi-branch case — a SOLE
        // such branch was caught above as a one-variant tag union (bare return),
        // so by here identity is the correct one-hop advice. Identity payloads
        // carry the __type_ref sentinel; a real field name means the user wrote
        // explicit braces around a single field. (Moved from per-branch parse so
        // the advice can be count-aware — see parseBranch.)
        for (branches.items) |*br| {
            if (br.payload.is_wildcard) continue;
            if (br.payload.fields.len != 1) continue;
            if (std.mem.eql(u8, br.payload.fields[0].name, "__type_ref")) continue;
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "single field in braces - use identity syntax '| {s} {s}' instead of '| {s} {{ {s}: {s} }}'",
                .{ br.name, br.payload.fields[0].type, br.name, br.payload.fields[0].name, br.payload.fields[0].type },
            );
        }

        // Every `{`-led return type is a field list — run the one parser on
        // all of them, not only the comma-free ones: `isSingleFieldRecordType`'s
        // comma count can't see a fused field after a comma (`b: i64 c: i64`)
        // or a malformed entry (`5`, `b:`); the emitter relies on this
        // validation and panics on an unparseable record (210_276/277/278).
        // The single-field collapse verdict runs on a list that already parsed.
        if (return_type) |rt| {
            const rt_trimmed = std.mem.trim(u8, rt, " \t");
            if (rt_trimmed.len > 0 and rt_trimmed[0] == '{') {
                try self.rejectMalformedRecordType(rt, event_line_index + 1, "record return");
                if (isSingleFieldRecordType(rt)) {
                    return self.fail(
                        .PARSE003,
                        event_line_index + 1,
                        1,
                        "single field in record return `{s}` — collapse to the scalar `-> <type>`; a record return is for two or more fields",
                        .{rt},
                    );
                }
            }
        }

        // A bare return `-> T` and named `|` outcome branches are different
        // contracts, and only one survives: `return_type` wins, so every
        // declared `| branch` is unreachable at any call site ("a bare
        // return has no tags"), and a `| ?!` panic arm is worse — it joins
        // the outcome union while the bare return emits an invalid empty
        // tag, which is raw-Zig death downstream. Declared vocabulary that
        // cannot be spelled must refuse, not drop or corrupt. Effect (`!`)
        // arms stay legal — they are yields, not outcomes (210_189 and the
        // pump `! ?polled` decls pin the legal mixes).
        if (return_type != null) {
            for (branches.items) |b| {
                if (b.kind == .terminal) {
                    return self.fail(
                        .PARSE003,
                        event_line_index + 1,
                        1,
                        "tor '{s}' declares a bare return `-> {s}` AND named `| {s}` outcomes — a bare return has no tags, so every declared branch is unreachable at the call site. Pick one contract: `-> T` alone, or named `| branch` outcomes with no `->`",
                        .{ if (path.segments.len > 0) path.segments[path.segments.len - 1] else "?", return_type.?, b.name },
                    );
                }
            }
        }

        // `[transform]` declares WHAT (a transformation intent); `[comptime]`
        // declares WHERE (it emits into the backend). A transform tor without
        // `[comptime]` is never registered as a pass, so it silently does
        // nothing at every call site — the author's mistake is invisible.
        //
        // The invariant is universal and was, until now, unenforced: MEASURED
        // 2026-07-31, every `[transform]` tor declaration in koru_std/ and
        // tests/ carries `[comptime]`. The lone exception is 210_029, the test
        // that exists to have this refused.
        if (annotation_parser.hasPart(all_annotations.items, "transform") and
            !annotation_parser.hasPart(all_annotations.items, "comptime"))
        {
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "tor '{s}' has [transform] but is missing [comptime] — [transform] declares the intent, [comptime] is what emits the pass; without both the transform is never registered and every call site silently does nothing",
                .{if (path.segments.len > 0) path.segments[path.segments.len - 1] else "?"},
            );
        }

        // Copy annotations verbatim — comptime is explicit, never synthesized.
        var annotations_copy = try self.allocator.alloc([]const u8, all_annotations.items.len);
        for (all_annotations.items, 0..) |ann, i| {
            annotations_copy[i] = try self.allocator.dupe(u8, ann);
        }

        var event_decl = ast.EventDecl{
            .path = path,
            .input = input,
            .branches = try branches.toOwnedSlice(self.allocator),
            .return_type = return_type,
            .return_phantom = return_phantom,
            .is_public = is_public,
            .is_implicit_flow = is_implicit_flow,
            .annotations = annotations_copy,
            .prose = self.takePendingProse(),
            .location = self.getUserDeclStartLocation(event_line_index),
            .module = try self.allocator.dupe(u8, self.module_name),
        };
        // Ownership transferred into event_decl; disarm the errdefer above.
        return_type = null;
        return_phantom = null;

        // Normalize kebab names -> snake BEFORE registration: the registry
        // KEBAB-CANONICAL: registry deep-copies the names verbatim (kebab).
        // Lookups come through the same verbatim path; emission lowers.

        log_debug("PARSER: Created EventDecl module='{s}', path.module_qualifier={s}\n", .{ event_decl.module, if (event_decl.path.module_qualifier) |m| m else "null" });

        // Register the event with the type registry
        const path_str = try self.pathToString(event_decl.path);
        defer self.allocator.free(path_str);
        try self.registry.registerEvent(path_str, &event_decl);

        return event_decl;
    }

    fn parseEventDecl(self: *Parser, is_public: bool) !ast.EventDecl {
        try self.expectNotEOF("unexpected end of file while parsing tor declaration");

        const line = self.lines[self.current];
        self.current += 1;
        const event_line_index = self.current - 1;

        // Parse: ~[pub] tor[annotations] <path> { <fields> }
        const after_event = if (lexer.afterPrefix(line, "~pub tor")) |ae|
            ae
        else if (lexer.afterPrefix(line, "~tor")) |ae|
            ae
        else {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed tor declaration",
                .{},
            );
        };

        // Check for annotations: [pure|fusible|...]
        var annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        defer annotations.deinit(self.allocator);

        const path_start = try self.parseDeclAnnotations(after_event, &annotations);

        const trimmed_path_start = lexer.trim(path_start);
        const brace_idx_opt = std.mem.indexOf(u8, trimmed_path_start, "{");
        const parsed_path_str = if (brace_idx_opt) |idx|
            lexer.trim(trimmed_path_start[0..idx])
        else
            trimmed_path_start;

        if (parsed_path_str.len == 0) {
            return self.fail(
                .PARSE003,
                event_line_index + 1,
                1,
                "tor declaration missing name",
                .{},
            );
        }

        try self.rejectVariantTagOnTor(parsed_path_str, event_line_index);
        try self.rejectSnakeName(parsed_path_str, event_line_index, "tor");
        var path = try lexer.parseQualifiedPath(self.allocator, parsed_path_str, ast);
        errdefer path.deinit(self.allocator);
        try self.rejectUnspellableDeclName(event_line_index, path, "tor", false);

        const shape_source = if (brace_idx_opt) |idx|
            trimmed_path_start[idx..]
        else
            "";
        var input = try self.parseEventInputShape(shape_source, event_line_index);
        errdefer input.deinit(self.allocator);

        // Parse branches (continuation lines starting with |)
        var branches = try std.ArrayList(ast.Branch).initCapacity(self.allocator, 8);
        errdefer {
            for (branches.items) |*branch| {
                branch.deinit(self.allocator);
            }
            branches.deinit(self.allocator);
        }

        try self.parseTrailingBranches(&branches);
        // parseBranch handles line advancement including multi-line payloads

        // Check if this is an implicit flow event
        const is_implicit_flow = self.checkImplicitFlowEvent(&input);

        var event_decl = ast.EventDecl{
            .path = path,
            .input = input,
            .branches = try branches.toOwnedSlice(self.allocator),
            .is_public = is_public,
            .is_implicit_flow = is_implicit_flow,
            .annotations = try annotations.toOwnedSlice(self.allocator),
            .prose = self.takePendingProse(),
            .location = self.getUserDeclStartLocation(event_line_index),
            .module = try self.allocator.dupe(u8, self.module_name),
        };

        // KEBAB-CANONICAL: registry deep-copies the names verbatim (kebab).
        // See the matching note at the other EventDecl registration site.

        // Register the event with the type registry
        const path_str = try self.pathToString(event_decl.path);
        defer self.allocator.free(path_str);
        try self.registry.registerEvent(path_str, &event_decl);

        return event_decl;
    }

    fn parseProcDeclWithAnnotations(self: *Parser, annotations: [][]const u8) !ast.ProcDecl {
        try self.expectNotEOF("unexpected end of file while parsing proc declaration");

        const line = self.lines[self.current];
        // Capture the decl's start BEFORE the cursor consumes the body —
        // getCurrentLocation() at build time names the line AFTER the decl.
        const decl_line_index = self.current;
        self.current += 1;

        // Parse: ~[annotations]proc <path> { ... }
        const trimmed = lexer.trim(line);
        const after_tilde = lexer.trim(trimmed[1..]); // Skip ~

        // Skip past annotations if present (both inline and vertical syntax)
        var remaining = after_tilde;
        if (std.mem.startsWith(u8, after_tilde, "[")) {
            const result = try self.parseAnnotationBlock(after_tilde, self.current - 1);
            defer {
                self.freeParsedAnnotations(result.annotations);
            }
            // We don't need the annotations, just skip past them — but this
            // re-scan is the only place the prose survives when the block was
            // written directly above the construct, so it is stashed here.
            self.stashProse(result.prose);
            remaining = lexer.trim(result.remaining);
        }

        // Reject "pub proc" - only events can be public
        if (lexer.afterPrefix(remaining, "pub proc")) |_| {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "'pub' is not valid on proc declarations - only events can be public",
                .{},
            );
        }

        // Handle "proc" prefix
        const after_proc = if (lexer.afterPrefix(remaining, "proc")) |ap|
            ap
        else {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed proc declaration",
                .{},
            );
        };

        // A file closure and a braced body share the same declaration head.
        // Stop before the body, including when the filename contains '=' or '{'.
        const delimiter_idx = std.mem.indexOfAny(u8, after_proc, "{@=") orelse
            return self.fail(.PARSE003, self.current, 1, "proc declaration missing body", .{});
        const body_spec = after_proc[delimiter_idx..];
        if (body_spec[0] == '=')
            return self.fail(.PARSE003, self.current, 1, "proc declarations must use braces or a file source. The '=' syntax is only valid on flows.", .{});
        const body_file: ?[]const u8 = if (body_spec[0] == '@') blk: {
            if (delimiter_idx == 0 or !std.ascii.isWhitespace(after_proc[delimiter_idx - 1]) or
                !std.mem.startsWith(u8, body_spec, "@\""))
                return self.fail(.PARSE003, self.current, delimiter_idx + 1, "expected a proc file source @\"path\"", .{});
            const end = std.mem.indexOfScalarPos(u8, body_spec, 2, '"') orelse
                return self.fail(.PARSE003, self.current, 1, "proc file source requires a closing quote", .{});
            if (end == 2)
                return self.fail(.PARSE003, self.current, 1, "empty proc file path", .{});
            const tail = lexer.trim(body_spec[end + 1 ..]);
            if (tail.len != 0 and !std.mem.startsWith(u8, tail, "//"))
                return self.fail(.PARSE003, self.current, 1, "unexpected text after proc file source", .{});
            break :blk body_spec[2..end];
        } else null;

        const parsed_path_str = lexer.trim(after_proc[0..delimiter_idx]);

        // Check for |variant suffix (e.g., "blur|gpu" or "compute|naive")
        var target: ?[]const u8 = null;
        var path_for_parsing = parsed_path_str;

        if (std.mem.indexOfScalar(u8, parsed_path_str, '|')) |pipe_idx| {
            // Split at pipe: path before, variant after
            path_for_parsing = lexer.trim(parsed_path_str[0..pipe_idx]);
            const target_str = lexer.trim(parsed_path_str[pipe_idx + 1 ..]);
            // Parens are never legal in a variant name — `(` opens arg lists at
            // call sites, so a qualifier rides in brackets: `|zig[optimized]`.
            if (std.mem.indexOfAny(u8, target_str, "()")) |_| {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "variant names cannot contain parentheses — write the qualifier in brackets: `|zig[optimized]`, not `|zig(optimized)`",
                    .{},
                );
            }
            if (target_str.len > 0) {
                target = try self.allocator.dupe(u8, target_str);
            }
        }

        try self.rejectDotNamespace(path_for_parsing, self.current - 1);
        try self.rejectSnakeName(path_for_parsing, self.current - 1, "proc");
        var path = try lexer.parseQualifiedPath(self.allocator, path_for_parsing, ast);
        errdefer path.deinit(self.allocator);
        try self.rejectUnspellableDeclName(decl_line_index, path, "proc", true);

        errdefer if (target) |t| self.allocator.free(t);
        // External bodies are opaque provider input, including binary assets.
        // Never lex their contents for Koru braces or inline flows.
        const extraction_result: FlowExtractionResult = if (body_file) |file| .{
            .modified_body = self.readSourceFile(file) catch |err|
                return self.fail(.PARSE003, self.current, 1, "failed to read proc body '{s}': {s}", .{ file, @errorName(err) }),
            .flows = &.{},
        } else blk: {
            const body_start_line = self.current;
            const raw_body = try self.extractProcBody(body_spec);
            for (annotations) |ann| {
                if (std.mem.eql(u8, ann, "raw"))
                    break :blk .{ .flows = &.{}, .modified_body = raw_body };
            }
            defer self.allocator.free(raw_body);
            break :blk try self.extractInlineFlows(raw_body, body_start_line);
        };

        // Copy annotations
        var annotations_copy = try self.allocator.alloc([]const u8, annotations.len);
        for (annotations, 0..) |ann, i| {
            annotations_copy[i] = try self.allocator.dupe(u8, ann);
        }

        // Check for ~[pure] annotation
        var is_pure = false;
        var is_threaded = false;
        for (annotations) |ann| {
            if (std.mem.eql(u8, ann, "pure")) {
                is_pure = true;
            } else if (std.mem.eql(u8, ann, "threaded")) {
                is_threaded = true;
            }
        }

        return ast.ProcDecl{
            .body_file = if (body_file) |file| try self.allocator.dupe(u8, file) else null,
            .path = path,
            .body = ast.Source{
                .text = extraction_result.modified_body,
                .location = self.getCurrentLocation(),
                .scope = ast.CapturedScope{ .bindings = &[_]ast.ScopeBinding{} },
                .phantom_type = null,
            },
            .inline_flows = extraction_result.flows,
            .annotations = annotations_copy,
            .prose = self.takePendingProse(),
            .target = target,
            .is_pure = is_pure,
            .is_threaded = is_threaded,
            // is_transitively_pure defaults to false, will be set by purity checker
            .location = self.getLineLocation(decl_line_index, lexer.getIndent(line)),
            .module = try self.allocator.dupe(u8, self.module_name),
        };
    }

    fn parseProcDecl(self: *Parser) !ast.ProcDecl {
        try self.expectNotEOF("unexpected end of file while parsing proc declaration");

        const line = self.lines[self.current];
        // Capture the decl's start BEFORE the cursor consumes the body —
        // getCurrentLocation() at build time names the line AFTER the decl.
        const decl_line_index = self.current;
        self.current += 1;

        // Parse: ~proc[annotations] <path> { ... }
        const after_proc = lexer.afterPrefix(line, "~proc") orelse {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed proc declaration",
                .{},
            );
        };

        // Check for annotations: [pure|async|...]
        var annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        defer annotations.deinit(self.allocator);

        const path_start = try self.parseDeclAnnotations(after_proc, &annotations);

        // Find the path (everything before the first {)
        const brace_idx = std.mem.indexOf(u8, path_start, "{") orelse {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "proc declaration missing body",
                .{},
            );
        };

        const parsed_path_str = lexer.trim(path_start[0..brace_idx]);

        // Check for |variant suffix (e.g., "blur|gpu" or "compute|naive")
        var target: ?[]const u8 = null;
        var path_for_parsing = parsed_path_str;

        if (std.mem.indexOfScalar(u8, parsed_path_str, '|')) |pipe_idx| {
            // Split at pipe: path before, variant after
            path_for_parsing = lexer.trim(parsed_path_str[0..pipe_idx]);
            const target_str = lexer.trim(parsed_path_str[pipe_idx + 1 ..]);
            // Parens are never legal in a variant name — `(` opens arg lists at
            // call sites, so a qualifier rides in brackets: `|zig[optimized]`.
            if (std.mem.indexOfAny(u8, target_str, "()")) |_| {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "variant names cannot contain parentheses — write the qualifier in brackets: `|zig[optimized]`, not `|zig(optimized)`",
                    .{},
                );
            }
            if (target_str.len > 0) {
                target = try self.allocator.dupe(u8, target_str);
            }
        }

        try self.rejectDotNamespace(path_for_parsing, self.current - 1);
        try self.rejectSnakeName(path_for_parsing, self.current - 1, "proc");
        var path = try lexer.parseQualifiedPath(self.allocator, path_for_parsing, ast);
        errdefer path.deinit(self.allocator);
        try self.rejectUnspellableDeclName(decl_line_index, path, "proc", true);

        // Extract the body (balanced braces).
        // Capture the body's start line BEFORE extractProcBody advances self.current,
        // so inline-flow rejection can point at the right source location.
        const body_start_line = self.current;
        var raw_body_owned = true;
        const raw_body = try self.extractProcBody(path_start[brace_idx..]);
        errdefer if (raw_body_owned) self.allocator.free(raw_body);

        // Check if this proc has the [raw] annotation - if so, skip inline flow extraction
        var has_raw_annotation = false;
        for (annotations.items) |ann| {
            if (std.mem.eql(u8, ann, "raw")) {
                has_raw_annotation = true;
                break;
            }
        }

        // Extract inline flows and get modified body (unless [raw] annotation is present)
        const extraction_result = if (has_raw_annotation) blk: {
            raw_body_owned = false;
            break :blk FlowExtractionResult{ .flows = &.{}, .modified_body = raw_body };
        } else blk: {
            const result = try self.extractInlineFlows(raw_body, body_start_line);
            self.allocator.free(raw_body);
            raw_body_owned = false;
            break :blk result;
        };

        // Debug output for flow extraction
        const path_debug = try self.pathToString(path);
        defer self.allocator.free(path_debug);

        // Debug: Show modified body if flows were found
        if (extraction_result.flows.len > 0 or extraction_result.modified_body.len != raw_body.len) {}

        const proc_decl = ast.ProcDecl{
            .path = path,
            .body = ast.Source{
                .text = extraction_result.modified_body,
                .location = self.getCurrentLocation(),
                .scope = ast.CapturedScope{ .bindings = &[_]ast.ScopeBinding{} },
                .phantom_type = null,
            },
            .inline_flows = extraction_result.flows,
            .annotations = try annotations.toOwnedSlice(self.allocator),
            .prose = self.takePendingProse(),
            .target = target,
            .location = self.getLineLocation(decl_line_index, lexer.getIndent(line)),
            .module = try self.allocator.dupe(u8, self.module_name),
        };

        // Register the proc with the type registry
        const path_str = try self.pathToString(proc_decl.path);
        defer self.allocator.free(path_str);
        try self.registry.registerProc(path_str, &proc_decl);

        return proc_decl;
    }

    const FlowExtractionResult = struct {
        modified_body: []const u8,
        flows: []ast.Flow,
    };

    fn extractInlineFlows(self: *Parser, body: []const u8, body_start_line: usize) !FlowExtractionResult {
        var extracted_flows = try std.ArrayList(ast.Flow).initCapacity(self.allocator, 0);
        errdefer {
            for (extracted_flows.items) |*flow| {
                flow.deinit(self.allocator);
            }
            extracted_flows.deinit(self.allocator);
        }

        var modified_body = try std.ArrayList(u8).initCapacity(self.allocator, body.len);
        defer modified_body.deinit(self.allocator);

        // Split body into lines for processing
        var body_lines = try std.ArrayList([]const u8).initCapacity(self.allocator, 32);
        defer body_lines.deinit(self.allocator);

        var line_iter = std.mem.splitScalar(u8, body, '\n');
        while (line_iter.next()) |line| {
            try body_lines.append(self.allocator, line);
        }

        // Process line by line
        var i: usize = 0;
        // This ensures numbering matches the emitter's global numbering

        while (i < body_lines.items.len) {
            const line = body_lines.items[i];
            const trimmed = lexer.trim(line);
            const current_indent = lexer.getIndent(line);

            // Check if this line contains an inline flow
            // Patterns: "~...", "return ~...", "const name = ~..."
            //
            // Keyword filter uses word-boundary check — `~process_int` must not
            // be mis-read as `~proc`, and `~event_handler` must not be mis-read
            // as `~event`. The next char after the keyword must be a non-identifier
            // (space, `{`, `(`, end-of-line, etc.) for it to count as a keyword.
            const has_inline_flow = blk: {
                if (lexer.startsWith(trimmed, "~")) {
                    if (startsWithKeyword(trimmed, "~proc") or
                        startsWithKeyword(trimmed, "~tor") or
                        startsWithKeyword(trimmed, "~import") or
                        startsWithKeyword(trimmed, "~pub") or
                        startsWithKeyword(trimmed, "~for") or
                        startsWithKeyword(trimmed, "~if") or
                        startsWithKeyword(trimmed, "~else") or
                        startsWithKeyword(trimmed, "~while") or
                        startsWithKeyword(trimmed, "~match") or
                        startsWithKeyword(trimmed, "~struct") or
                        startsWithKeyword(trimmed, "~type"))
                    {
                        // host-language keyword, not an inline flow
                    } else {
                        break :blk true;
                    }
                }
                if (lexer.startsWith(trimmed, "return ~")) {
                    break :blk true;
                }
                if (lexer.startsWith(trimmed, "const ")) {
                    if (std.mem.indexOf(u8, trimmed, " = ~")) |_| {
                        break :blk true;
                    }
                }
                break :blk false;
            };

            if (has_inline_flow) {
                // FEATURE GATE: inline flows in proc bodies are currently disabled.
                // The extraction + codegen path below is preserved (unreachable from
                // user code) so we can re-enable the feature later by removing this
                // rejection block. See koru/CLAUDE.md and the regression-triage doc.
                try errors.inlineFlowInProc(
                    &self.reporter,
                    body_start_line + i,
                    current_indent + 1,
                    trimmed,
                );
                return error.ParseError;
            }

{                // Not a flow, keep line as-is
                try modified_body.appendSlice(self.allocator, line);
                try modified_body.append(self.allocator, '\n');
                i += 1;
            }
        }

        // Remove trailing newline if present
        if (modified_body.items.len > 0 and modified_body.items[modified_body.items.len - 1] == '\n') {
            _ = modified_body.pop();
        }

        return FlowExtractionResult{
            .modified_body = try modified_body.toOwnedSlice(self.allocator),
            .flows = try extracted_flows.toOwnedSlice(self.allocator),
        };
    }

    fn pathToString(self: *Parser, path: ast.DottedPath) ![]const u8 {
        return path.qualifiedAlloc(self.allocator);
    }

    /// `~` for a host-embedding file, nothing for pure `.k`. A hint that shows a
    /// spelling has to show the spelling THIS file uses — a `.k` author who copies
    /// a `~` out of a diagnostic gets a second error for their trouble.
    fn tilde(self: *const Parser) []const u8 {
        return if (self.is_k) "" else "~";
    }

    /// One SEGMENT of an import alias is a bare identifier. An alias key may
    /// itself be a module prefix (`vend/pkg`) — `isUsableModulePrefix` checks
    /// each segment — because resolution matches the LONGEST declared prefix
    /// (module_resolver.longestAliasMatch), not the first segment.
    fn isUsableAlias(alias: []const u8) bool {
        if (alias.len == 0) return false;
        if (!std.ascii.isAlphabetic(alias[0]) and alias[0] != '_') return false;
        for (alias[1..]) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
        }
        return true;
    }

    /// Apply a `std/compiler:paths { alias: ./path }` declaration to the live
    /// resolver config. A no-op for every other invocation.
    ///
    /// `../` is deliberately allowed here where imports forbid it: the import
    /// validator guards USE sites, which are always alias-relative. A declaration
    /// is where an escape out of the tree gets written down and read, and that is
    /// exactly the job koru.json used to hold.
    fn applyPathsDirective(self: *Parser, flow: *const ast.Flow, directive_line: usize) !void {
        const path = flow.inv().path;
        if (path.segments.len != 1 or !std.mem.eql(u8, path.segments[0], "paths")) return;
        const qualifier = path.module_qualifier orelse return;
        // parseQualifiedPath normalizes `/` to `.`, so the slash and dot spellings
        // arrive here identically.
        if (!std.mem.eql(u8, qualifier, "std.compiler")) return;

        var source_text: ?[]const u8 = null;
        for (flow.inv().args) |arg| {
            if (std.mem.eql(u8, arg.name, "source")) source_text = arg.value;
        }
        const body = source_text orelse {
            return self.fail(.KORU172, directive_line, 1, "std/compiler:paths requires a block: {s}std/compiler:paths {{ alias: ./path }}", .{self.tilde()});
        };

        const resolver = self.resolver orelse {
            return self.fail(.KORU172, directive_line, 1, "std/compiler:paths declares import aliases, so it needs a module resolver - this parse was started without one", .{});
        };

        var lines = std.mem.tokenizeAny(u8, body, "\n");
        while (lines.next()) |raw| {
            var line = lexer.trim(raw);
            if (std.mem.indexOf(u8, line, "//")) |c| line = lexer.trim(line[0..c]);
            if (line.len == 0) continue;
            if (std.mem.endsWith(u8, line, ",")) line = lexer.trim(line[0 .. line.len - 1]);
            if (line.len == 0) continue;

            const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
                return self.fail(.KORU172, directive_line, 1, "std/compiler:paths - each line is `alias: path`, got `{s}`", .{line});
            };

            const alias = lexer.trim(line[0..colon]);
            const target = lexer.trim(line[colon + 1 ..]);

            if (!isUsableModulePrefix(alias)) {
                return self.fail(.KORU172, directive_line, 1, "std/compiler:paths - `{s}` cannot be an import alias; each segment is a bare identifier (letters, digits, `_`) separated by `/`", .{alias});
            }
            const first_segment = if (std.mem.indexOfScalar(u8, alias, '/')) |s| alias[0..s] else alias;
            if (std.mem.eql(u8, first_segment, "main")) {
                return self.fail(.KORU172, directive_line, 1, "std/compiler:paths - the alias `main` is reserved for the entry module", .{});
            }
            if (target.len == 0) {
                return self.fail(.KORU172, directive_line, 1, "std/compiler:paths - alias `{s}` has no path", .{alias});
            }

            // A `{{ flag:name }}` naming a flag nobody supplied is refused at the
            // DECLARATION, not left to resolve into a path that happens to exist.
            var ref_buf: [8][]const u8 = undefined;
            for (module_resolver_mod.ModuleResolver.flagRefs(target, &ref_buf)) |ref| {
                if (resolver.flagValue(ref) == null) {
                    return self.fail(.KORU172, directive_line, 1, "std/compiler:paths - alias `{s}` interpolates `{{{{ flag:{s} }}}}` but no `--{s}=<value>` was supplied", .{ alias, ref, ref });
                }
            }

            try resolver.config.addPath(alias, target);
        }
    }

    /// A binding key is a module PREFIX (`koru/vaxis`), not a bare alias, so it
    /// is every segment of an alias joined by `/`. An empty segment fails, which
    /// is what rejects a leading, trailing, or doubled slash.
    fn isUsableModulePrefix(key: []const u8) bool {
        if (key.len == 0) return false;
        var segments = std.mem.splitScalar(u8, key, '/');
        while (segments.next()) |segment| {
            if (!isUsableAlias(segment)) return false;
        }
        return true;
    }

    /// Do two `paths` values name the same directory on disk? A koru.json value is
    /// project-root relative and a binding is already absolute by the time it gets
    /// here, so comparing the strings would call agreement a conflict.
    fn sameDirectory(self: *const Parser, existing: []const u8, candidate: []const u8, resolver: *module_resolver_mod.ModuleResolver) bool {
        if (std.mem.eql(u8, existing, candidate)) return true;
        const anchored = if (std.fs.path.isAbsolute(existing))
            self.allocator.dupe(u8, existing) catch return false
        else
            std.fs.path.join(self.allocator, &[_][]const u8{ resolver.project_root, existing }) catch return false;
        defer self.allocator.free(anchored);
        const real = std.fs.cwd().realpathAlloc(self.allocator, anchored) catch return false;
        defer self.allocator.free(real);
        return std.mem.eql(u8, real, candidate);
    }

    /// Apply a `std/vendor:bindings { module: ./path }` declaration to the live
    /// resolver config, so a tree that was pinned under a name is IMPORTABLE
    /// under that same name. A no-op for every other invocation.
    ///
    /// This sits beside `applyPathsDirective` and is here for the same reason:
    /// parse and resolve are one pass, so a redirect must land before the import
    /// that reads it. The hash check does NOT move — it stays a transform in
    /// koru_std/vendor.kz, because it needs the tree on disk rather than the
    /// parse. So the declaration says the path once and the two halves take it
    /// from there: the parser makes the name resolve, the transform makes the
    /// bytes hold still.
    fn applyVendorBindings(self: *Parser, flow: *const ast.Flow, directive_line: usize) !void {
        const path = flow.inv().path;
        if (path.segments.len != 1 or !std.mem.eql(u8, path.segments[0], "bindings")) return;
        const qualifier = path.module_qualifier orelse return;
        // parseQualifiedPath normalizes `/` to `.`, so both spellings arrive here
        // identically.
        if (!std.mem.eql(u8, qualifier, "std.vendor")) return;

        var source_text: ?[]const u8 = null;
        for (flow.inv().args) |arg| {
            if (std.mem.eql(u8, arg.name, "source")) source_text = arg.value;
        }
        // A missing block is the transform's diagnostic to give — it says the same
        // thing with the tilde the file actually uses. Leaving it alone here keeps
        // one fault to one message.
        const body = source_text orelse return;

        // No resolver: register nothing and say nothing. This is where a binding
        // differs from `std/compiler:paths`, which refuses — a paths declaration
        // has NO effect other than registration, so a parse that cannot register
        // it has silently dropped the user's whole instruction. A binding's
        // contract is the PIN, and the pin is enforced by the comptime transform
        // no matter which parse saw the block; the redirect is an additional
        // service. Refusing here made a bindings block inside an IMPORTED module
        // fail outright, which is a shape that compiled before the redirect
        // existed — pinned by 115_046. If a program then leans on a redirect that
        // was never registered, its import fails loudly at the import site.
        const resolver = self.resolver orelse return;

        var lines = std.mem.tokenizeAny(u8, body, "\n");
        while (lines.next()) |raw| {
            var line = lexer.trim(raw);
            if (std.mem.indexOf(u8, line, "//")) |c| line = lexer.trim(line[0..c]);
            if (line.len == 0) continue;
            if (std.mem.endsWith(u8, line, ",")) line = lexer.trim(line[0 .. line.len - 1]);
            if (line.len == 0) continue;

            const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
                return self.fail(.KORU171, directive_line, 1, "std/vendor:bindings - each line is `module: ./path`, got `{s}`", .{line});
            };

            const module = lexer.trim(line[0..colon]);
            const target = lexer.trim(line[colon + 1 ..]);

            if (!isUsableModulePrefix(module)) {
                return self.fail(.KORU171, directive_line, 1, "std/vendor:bindings - `{s}` cannot be a module name; each segment is a bare identifier (letters, digits, `_`) separated by `/`", .{module});
            }
            if (target.len == 0) {
                return self.fail(.KORU171, directive_line, 1, "std/vendor:bindings - `{s}` has no path", .{module});
            }

            // The path is written relative to the FILE that declares it — the only
            // anchor its author can see. A koru.json `paths` value is relative to
            // the PROJECT ROOT instead, so registering the text as written would
            // resolve it against a different directory the moment a koru.json sits
            // anywhere above this file. The pin would then hash one tree while the
            // import read another, which is the split this whole feature exists to
            // close. Resolving to absolute here makes the two halves name one
            // directory by construction rather than by coincidence.
            const declared_in = std.fs.path.dirname(flow.location.file) orelse ".";
            const anchored = try std.fs.path.join(self.allocator, &[_][]const u8{ declared_in, target });
            defer self.allocator.free(anchored);
            const absolute: ?[]const u8 = std.fs.cwd().realpathAlloc(self.allocator, anchored) catch null;
            defer if (absolute) |a| self.allocator.free(a);
            // A path that does not exist stays as written, so the missing tree is
            // reported by the check that knows what a tree is, not as a resolver
            // miss on a name the author never typed.
            const effective = absolute orelse target;

            // Two declarations naming the same module and disagreeing about where
            // it lives is the exact fault this feature exists to remove — pinning
            // one tree while importing another. Silently preferring either one
            // hides it, so it is refused and both paths are named. The comparison
            // is between resolved directories, so koru.json saying the same thing
            // in its own anchor is agreement, not conflict.
            if (resolver.config.paths.get(module)) |existing| {
                if (existing.len != 1 or !self.sameDirectory(existing[0], effective, resolver)) {
                    return self.fail(.KORU171, directive_line, 1, "std/vendor:bindings pins `{s}` at `{s}`, but it already resolves to `{s}` - one of the two is importing a tree it is not checking", .{ module, target, existing[0] });
                }
                continue;
            }

            try resolver.config.addPath(module, effective);
        }
    }

    /// Check if an event is an implicit flow event
    /// Returns true if the event has exactly one parameter of type Source
    fn checkImplicitFlowEvent(self: *Parser, input: *const ast.Shape) bool {
        _ = self; // Parser context not needed for this check

        // Must have exactly one field
        if (input.fields.len != 1) return false;

        const field = input.fields[0];

        // Check for Source parameter named "source"
        if (std.mem.eql(u8, field.name, "source") and field.is_source) {
            return true;
        }

        return false;
    }

    /// Create an invocation with synthetic Source argument for implicit flow events
    fn createImplicitFlowInvocation(self: *Parser, original: ast.Invocation, continuations: []ast.Continuation, event_type: type_registry.EventType) !ast.Invocation {
        _ = continuations; // No longer needed

        // Determine which field is the implicit flow field. No Source field
        // means there is nothing to inject — return the invocation unchanged.
        // (This was `undefined` + conditional assignment: an event WITHOUT a
        // Source input reaching here read garbage memory and overflowed in
        // the allocator. Latent until 2026-07-02.)
        var flow_field_name: ?[]const u8 = null;

        // EventType has input shape info
        const input_shape = event_type.input_shape orelse return original;
        for (input_shape.fields) |field| {
            if (std.mem.eql(u8, field.type, "Source")) {
                flow_field_name = field.name;
                break;
            }
        }
        const source_field_name = flow_field_name orelse return original;

        // Check if source arg already exists - don't add duplicate
        var has_source_arg = false;
        for (original.args) |arg| {
            if (std.mem.eql(u8, arg.name, source_field_name)) {
                has_source_arg = true;
                break;
            }
        }

        // If source already exists, return original unchanged
        if (has_source_arg) {
            return original;
        }

        // Create new args array with the synthetic Source argument
        var new_args = try std.ArrayList(ast.Arg).initCapacity(self.allocator, original.args.len + 1);
        defer new_args.deinit(self.allocator);

        // Copy existing args
        for (original.args) |arg| {
            try new_args.append(self.allocator, arg);
        }

        // Create synthetic Source argument
        const source_arg = ast.Arg{
            .name = try self.allocator.dupe(u8, source_field_name),
            .value = try self.allocator.dupe(u8, "<implicit_source>"),
        };

        try new_args.append(self.allocator, source_arg);

        // Check if we need to add Program
        for (input_shape.fields) |field| {
            if (std.mem.eql(u8, field.type, "Program")) {
                const ast_arg = ast.Arg{
                    .name = try self.allocator.dupe(u8, field.name),
                    .value = try self.allocator.dupe(u8, "<program_ast>"),
                };
                try new_args.append(self.allocator, ast_arg);
                break;
            }
        }

        return ast.Invocation{
            .path = original.path,
            .args = try new_args.toOwnedSlice(self.allocator),
        };
    }

    fn createImplicitSourceInvocation(self: *Parser, original: ast.Invocation, source_text: []const u8, phantom_type: ?[]const u8, event_type: type_registry.EventType) !ast.Invocation {
        // Find the 'source' field of type Source
        var source_field_name: []const u8 = undefined;
        var found_source = false;
        var alternate_source_name: ?[]const u8 = null;
        var declared_tag: ?[]const u8 = null;

        const input_shape = event_type.input_shape orelse return original;
        for (input_shape.fields) |field| {
            if (!field.is_source) continue;
            // The kind tag is declared once, on the parameter:
            // `source: Source[text]` → type_annotations; the legacy
            // `Source<HTML>` phantom still supplies it too.
            const field_tag = if (field.type_annotations.len > 0)
                field.type_annotations[0]
            else
                field.phantom;
            if (std.mem.eql(u8, field.name, "source")) {
                source_field_name = field.name;
                declared_tag = field_tag;
                found_source = true;
                break;
            }
            // A Source parameter with a different name — tag fallback only.
            if (declared_tag == null) declared_tag = field_tag;
            alternate_source_name = field.name;
        }

        if (!found_source) {
            // Check if there's a Source parameter with a different name
            if (alternate_source_name) |alt_name| {
                // Get event name for error message
                const path_str = try self.pathToString(original.path);
                defer self.allocator.free(path_str);

                return self.fail(.PARSE001, self.current, 0, "Implicit source block syntax [Type]{{ }} requires parameter named 'source'. Event '{s}' has Source parameter named '{s}'. Either rename parameter to 'source' or use explicit syntax: ~{s}({s}: [Type]{{ }})", .{ path_str, alt_name, path_str, alt_name });
            }
            return original;
        }

        // The call site carries no kind tag (`{ }` / `@"path"` are tagless by
        // ruling) — the declaration's `Source[ann]` supplies it.
        const tag = phantom_type orelse declared_tag;
        return self.withSourceArg(original, source_text, tag, source_field_name);
    }

    /// Create implicit source invocation when event is not in registry
    /// (happens during module imports when fail_fast=false)
    /// Uses default field name "source"
    fn createImplicitSourceInvocationDefault(
        self: *Parser,
        original: ast.Invocation,
        source_text: []const u8,
        phantom_type: ?[]const u8,
    ) !ast.Invocation {
        return self.withSourceArg(original, source_text, phantom_type, "source");
    }

    /// The continuation bindings visible at this parse point, captured as a
    /// scope for a tor's `{{ }}` source block or expression arg.
    fn captureContextScope(self: *Parser) !ast.CapturedScope {
        var bindings = try std.ArrayList(ast.ScopeBinding).initCapacity(self.allocator, 4);
        defer bindings.deinit(self.allocator);

        for (self.context_stack.items) |ctx| {
            switch (ctx) {
                .in_continuation => |cont| {
                    if (cont.binding) |binding_name| {
                        try bindings.append(self.allocator, ast.ScopeBinding{
                            .name = try self.allocator.dupe(u8, binding_name),
                            .type = try self.allocator.dupe(u8, "unknown"), // Type inference would go here
                            .value_ref = try self.allocator.dupe(u8, binding_name),
                        });
                    }
                },
                else => {},
            }
        }
        return .{ .bindings = try bindings.toOwnedSlice(self.allocator) };
    }

    /// Rebuild `original` with a `field_name` arg carrying the tor's
    /// implicit `{{ }}` block as a Source — text, location, captured
    /// scope, phantom.
    fn withSourceArg(
        self: *Parser,
        original: ast.Invocation,
        source_text: []const u8,
        phantom_type: ?[]const u8,
        field_name: []const u8,
    ) !ast.Invocation {
        var new_args = try std.ArrayList(ast.Arg).initCapacity(self.allocator, original.args.len + 1);
        defer new_args.deinit(self.allocator);

        for (original.args) |arg| {
            try new_args.append(self.allocator, arg);
        }

        const source_value = try self.allocator.create(ast.Source);
        source_value.* = ast.Source{
            .text = try self.allocator.dupe(u8, source_text),
            .location = self.getCurrentLocation(),
            .scope = try self.captureContextScope(),
            .phantom_type = if (phantom_type) |pt| try self.allocator.dupe(u8, pt) else null,
        };

        try new_args.append(self.allocator, ast.Arg{
            .name = try self.allocator.dupe(u8, field_name),
            .value = try self.allocator.dupe(u8, source_text), // Keep string value for compatibility
            .source_value = source_value,
        });

        return ast.Invocation{
            .path = original.path,
            .args = try new_args.toOwnedSlice(self.allocator),
            .variant = original.variant,
        };
    }

    fn extractProcBody(self: *Parser, start: []const u8) ![]const u8 {
        var depth: i32 = 0;
        var body_lines = try std.ArrayList([]const u8).initCapacity(self.allocator, 8);
        defer body_lines.deinit(self.allocator);

        // First line contains the opening brace
        if (!std.mem.startsWith(u8, lexer.trim(start), "{")) {
            return error.ParseError;
        }

        // Debug: Starting extraction

        // Check if it's a single-line body
        // Look for a closing brace AFTER the opening brace
        var brace_count: i32 = 1; // We already have the opening brace
        var single_line_end: ?usize = null;
        for (start[1..], 1..) |c, idx| {
            if (c == '{') brace_count += 1;
            if (c == '}') {
                brace_count -= 1;
                if (brace_count == 0) {
                    single_line_end = idx;
                    break;
                }
            }
        }

        if (single_line_end) |end_idx| {
            // Single line body - extract everything between the braces
            const body_content = lexer.trim(start[1..end_idx]);
            // Single-line body
            return try self.allocator.dupe(u8, body_content);
        }

        // Multi-line body
        depth = 1;
        // Multi-line body
        try body_lines.append(self.allocator, start[1..]); // Skip opening brace

        while (self.current < self.lines.len) {
            const line = self.lines[self.current];
            self.current += 1;

            // Processing line

            // First check if this line would close the proc
            // A proc ends when we see a closing brace that would bring depth to 0
            var temp_depth = depth;
            var in_string = false;
            var in_char = false;
            var escape_count: usize = 0; // Track consecutive backslashes
            var i: usize = 0;

            while (i < line.len) {
                const c = line[i];

                // Skip line comments: everything after // is ignored
                if (!in_string and !in_char and c == '/' and i + 1 < line.len and line[i + 1] == '/') {
                    break; // Rest of line is comment, stop processing
                }

                // Zig multiline string: a `\\` that is NOT inside a `"…"` or
                // `'…'` literal opens a raw line whose remainder is DATA, and
                // it runs to end of line exactly like `//`. Without this the
                // two backslashes cancel in `escape_count` below and every
                // brace in the string moves the depth — in a `std.fmt` format
                // string a literal `}}` then counts as TWO closes, ending the
                // proc early and spilling its tail into the enclosing module.
                // Guarded on `!in_string`/`!in_char` so `"a\\b"` and `'\\'`
                // keep their ordinary escape handling.
                if (!in_string and !in_char and c == '\\' and i + 1 < line.len and line[i + 1] == '\\') {
                    break; // Rest of line is multiline-string content
                }

                // Track escape sequences: odd number of backslashes means next char is escaped
                if (c == '\\') {
                    escape_count += 1;
                    i += 1;
                    continue;
                }
                const is_escaped = (escape_count % 2) == 1;
                escape_count = 0;

                // Handle character literals
                if (c == '\'' and !is_escaped and !in_string) {
                    in_char = !in_char;
                }
                // Handle string literals
                else if (c == '"' and !is_escaped and !in_char) {
                    in_string = !in_string;
                }
                // Count braces only when not in strings or char literals
                else if (!in_string and !in_char) {
                    if (c == '{') temp_depth += 1;
                    if (c == '}') temp_depth -= 1;
                }

                i += 1;
            }

            // Check depth change

            // If this line would make depth go to 0 or negative, the proc is ending
            if (temp_depth <= 0) {
                // Don't include the closing brace line in the body
                // The line has already been consumed (self.current was incremented)
                depth = temp_depth; // Update depth to reflect we found the closing brace
                break;
            }

            // This line is part of the proc body, include it
            // Including line in body
            try body_lines.append(self.allocator, line);
            depth = temp_depth;
        }

        if (depth != 0) {
            log_debug("ERROR: Proc body extraction failed! Final depth = {}, body_lines count = {}\n", .{ depth, body_lines.items.len });
            if (body_lines.items.len > 0) {
                log_debug("  First line: {s}\n", .{body_lines.items[0]});
                if (body_lines.items.len > 1) {
                    const last = body_lines.items[body_lines.items.len - 1];
                    log_debug("  Last line: {s}\n", .{last});
                }
            }
            return self.fail(
                .PARSE004,
                self.current,
                1,
                "unbalanced braces in proc body",
                .{},
            );
        }

        // Join lines with newlines
        var total_len: usize = 0;
        for (body_lines.items, 0..) |line, i| {
            total_len += line.len;
            if (i < body_lines.items.len - 1) {
                total_len += 1; // for newline
            }
        }

        if (total_len == 0) {
            return try self.allocator.dupe(u8, "");
        }

        var result = try self.allocator.alloc(u8, total_len);
        var offset: usize = 0;
        for (body_lines.items, 0..) |line, i| {
            @memcpy(result[offset..][0..line.len], line);
            offset += line.len;
            if (i < body_lines.items.len - 1) {
                result[offset] = '\n';
                offset += 1;
            }
        }

        // Return final body

        return result;
    }

    // NOTE: parseEventTapWithAnnotations and parseEventTap removed.
    // Taps are now a library feature using the transform system.
    // See koru_std/taps.kz for the ~tap() transform implementation.

    fn parseFlow(self: *Parser, annotations: [][]const u8) anyerror!ast.Flow {
        try self.expectNotEOF("unexpected end of file while parsing flow");

        const location = self.getLineLocation(self.current, lexer.getIndent(self.lines[self.current]));
        const line = self.lines[self.current];
        const head_line_idx = self.current;
        self.current += 1;

        const trimmed = lexer.trim(line);
        const after_tilde = trimmed[1..]; // Skip ~

        // Skip past annotations if present (annotations were already parsed in parseKoruConstruct)
        var remaining = after_tilde;
        if (std.mem.startsWith(u8, after_tilde, "[")) {
            // Find the closing ] and skip past it
            if (std.mem.indexOf(u8, after_tilde, "]")) |close_pos| {
                remaining = lexer.trim(after_tilde[close_pos + 1 ..]);
            }
        }

        // Check if this uses implicit Source syntax
        // We look for patterns like:
        //   event_name {           - no args
        //   event_name() {         - empty args
        //   event_name(...) {      - with args
        //   module:event_name {    - module-qualified, no args
        //   event_name [type]"path" - file source syntax
        const trimmed_after = lexer.trim(remaining);

        // Check if it ends with { or <Type>{ - that's the marker for implicit flow/source syntax
        const has_implicit_flow_brace = std.mem.endsWith(u8, trimmed_after, "{");

        // File-source closure: the typed `<type>"path"` or the bare `@"path"` form
        // (the file twin of the inline `{` source block). The closure can appear
        // anywhere in the line — a `: bind` and an inline `|>` continuation may
        // follow the closing quote, and a chain of `|>` steps may precede it.
        const file_source_marker = findFileSourceMarker(trimmed_after);
        const has_implicit_file_source = file_source_marker != null;

        var invocation: ast.Invocation = undefined;
        var uses_implicit_flow = false;
        var uses_implicit_source = false;
        var implicit_source_text: ?[]const u8 = null;
        var implicit_source_phantom_type: ?[]const u8 = null;
        var implicit_source_bind_name: ?[]const u8 = null;
        var implicit_source_file_path: ?[]const u8 = null;
        var continuations: []ast.Continuation = undefined;

        if (has_implicit_file_source) {
            const marker = file_source_marker.?;

            // `<type>"path"` is removed — the call site echoed a tag the
            // parameter already declares.
            if (marker.typed) {
                return self.fail(.PARSE001, self.current, 0, "a typed file source `<type>\"path\"` was removed — declare the tag on the parameter (`source: Source[kind]`) and invoke with `@\"path\"`", .{});
            }

            // The file path runs from just after the `@"` to the next quote.
            const path_start = marker.marker_idx + 2;
            const path_rel_end = std.mem.indexOf(u8, trimmed_after[path_start..], "\"") orelse {
                return self.fail(.PARSE001, self.current, 0, "File source syntax requires a closing quote", .{});
            };
            const path_end = path_start + path_rel_end;
            const file_path = trimmed_after[path_start..path_end];

            // Split the invocation text off the front, then a `: bind` and
            // continuation tail off the back.
            const invocation_str = self.splitFileSource(trimmed_after, marker.marker_idx);
            const back = try self.extractFileBindTail(lexer.trim(trimmed_after[path_end + 1 ..]), self.getCurrentLocation());

            // Detect inline chain: `head() |> ... |> terminal <file>"path"` — the
            // file-source twin of the `… |> terminal {` chain handled below. For
            // chains the file closure rides on the TAIL (the terminal step), so
            // route it through parsePipelineContinuationBase, which builds the
            // source step there; the bind and continuations on the tail belong to
            // that step too, so they are not applied to the head here.
            const inline_pipe_arrow = findTopLevelPipeArrow(invocation_str);

            if (inline_pipe_arrow) |pipe_idx| {
                // Chain detected. Rebuild the tail with the file closure (path and
                // bind tail) glued back on, and hand it to parsePipelineContinuationBase.
                const head_str = lexer.trim(invocation_str[0..pipe_idx]);
                const tail_str = lexer.trim(invocation_str[pipe_idx + 2 ..]);
                const closure_str = lexer.trim(trimmed_after[marker.marker_idx..]);
                const tail_full = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ tail_str, closure_str });
                defer self.allocator.free(tail_full);
                if (back.bind) |bn| self.allocator.free(bn);

                invocation = try self.parseEventInvocation(head_str);
                errdefer invocation.deinit(self.allocator);

                const tail_cont = try self.parsePipelineContinuationBase(
                    tail_full,
                    lexer.getIndent(line),
                    location,
                    &.{},
                );

                var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                try cont_list.append(self.allocator, tail_cont);
                continuations = try cont_list.toOwnedSlice(self.allocator);
            } else {
                // Single event: read the file, bind, and continue — the file twin
                // of `fmt.blk { … }: f |> …`.
                invocation = try self.parseEventInvocation(invocation_str);
                errdefer invocation.deinit(self.allocator);

                const file_content = self.readSourceFile(file_path) catch |err| {
                    return self.fail(.PARSE001, self.current, 0, "Failed to read source file '{s}': {s}", .{ file_path, @errorName(err) });
                };

                uses_implicit_source = true;
                implicit_source_text = file_content;
                implicit_source_bind_name = back.bind;
                implicit_source_file_path = try self.allocator.dupe(u8, file_path);

                // Continuations: an inline `|>` on the same line (the twin of the
                // block-close `}: f |> …`) or the following lines.
                if (std.mem.indexOf(u8, back.rest, "|>") != null) {
                    continuations = try self.parseInlineContinuation(back.rest, lexer.getIndent(line), head_line_idx);
                } else {
                    continuations = try self.parseContinuations(lexer.getIndent(line));
                }
            }
        } else if (has_implicit_flow_brace) {
            // Parse event name and args up to the {
            const brace_idx = std.mem.lastIndexOf(u8, remaining, "{") orelse unreachable;
            const invocation_str = lexer.trim(remaining[0..brace_idx]);

            // Detect inline chain: `head() |> ... |> terminal {` where the terminal carries
            // a multi-line source block. The current branch was designed for a single
            // invocation before the `{`; for chains, the source-block decision belongs to
            // the terminal event, not the head. Reuse parsePipelineContinuationBase, which
            // already handles multi-line source blocks for new-line `|>` continuations.
            const inline_pipe_arrow = findTopLevelPipeArrow(invocation_str);

            if (inline_pipe_arrow) |pipe_idx| {
                // Chain detected. Split head/tail and route tail through the same
                // continuation parser used by new-line `|>` steps.
                const head_str = lexer.trim(invocation_str[0..pipe_idx]);
                const tail_str = lexer.trim(invocation_str[pipe_idx + 2 ..]);
                const tail_with_brace = try std.fmt.allocPrint(self.allocator, "{s} {{", .{tail_str});
                defer self.allocator.free(tail_with_brace);

                invocation = try self.parseEventInvocation(head_str);
                errdefer invocation.deinit(self.allocator);

                const tail_cont = try self.parsePipelineContinuationBase(
                    tail_with_brace,
                    lexer.getIndent(line),
                    location,
                    &.{},
                );

                var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                try cont_list.append(self.allocator, tail_cont);
                continuations = try cont_list.toOwnedSlice(self.allocator);
            } else {
                invocation = try self.parseEventInvocation(invocation_str);
                errdefer invocation.deinit(self.allocator);

                // Look up the event to determine if it expects Source
                const path_str = try self.pathToString(invocation.path);
                defer self.allocator.free(path_str);

                if (self.registry.getEventType(path_str)) |event_type| {
                    // Check if it has any Source parameter
                    var has_source_param = false;
                    if (event_type.input_shape) |shape| {
                        for (shape.fields) |field| {
                            if (field.is_source) {
                                has_source_param = true;
                                break;
                            }
                        }
                    }

                    if (has_source_param) {
                        // Parse as Source block (raw text) - used by both implicit flow and templates
                        uses_implicit_source = true;
                        const result = try self.parseImplicitSourceBlock(lexer.getIndent(line), null, false);
                        implicit_source_text = result.source;
                        errdefer self.allocator.free(implicit_source_text.?);
                        implicit_source_phantom_type = result.phantom_type;
                        implicit_source_bind_name = result.bind_name;
                        continuations = result.continuations;
                    } else {
                        // Parse as implicit flow block (no Source parameter)
                        uses_implicit_flow = true;
                        continuations = try self.parseImplicitFlowBlock(lexer.getIndent(line));
                    }
                } else {
                    // Event not found in registry - might be a keyword that hasn't been resolved yet.
                    // Assume it takes a Source parameter (optimistic parsing).
                    // If it's truly invalid, later passes will catch it after keyword resolution.
                    uses_implicit_source = true;
                    const result = try self.parseImplicitSourceBlock(lexer.getIndent(line), null, false);
                    implicit_source_text = result.source;
                    errdefer self.allocator.free(implicit_source_text.?);
                    implicit_source_phantom_type = result.phantom_type;
                    implicit_source_bind_name = result.bind_name;
                    continuations = result.continuations;
                }
            }
        } else {
            // Regular invocation (no implicit flow/source block)
            // Note: invocations ending with { are always caught by has_implicit_flow_brace
            // above, so parseEventInvocation is the only path here.
            invocation = try self.parseEventInvocation(remaining);
            errdefer invocation.deinit(self.allocator);

            // Check for invalid inline branch continuations: ~event() | branch |> _
            // Branch continuations must be on a new line - only void chaining (|>) is allowed inline
            // Look for `| ` followed by a word (not > or ?)
            // NOTE: Skip pipes inside { } braces (source blocks) and strings
            {
                var i: usize = 0;
                var brace_depth: i32 = 0;
                var in_string = false;
                while (i < remaining.len) : (i += 1) {
                    const c = remaining[i];

                    // Track string state (skip escaped quotes)
                    if (c == '"' and (i == 0 or remaining[i - 1] != '\\')) {
                        in_string = !in_string;
                        continue;
                    }

                    // Skip everything inside strings
                    if (in_string) continue;

                    // Track brace depth
                    if (c == '{') {
                        brace_depth += 1;
                        continue;
                    }
                    if (c == '}') {
                        brace_depth -= 1;
                        continue;
                    }

                    // Only check pipes at brace_depth 0 (outside source blocks)
                    if (brace_depth == 0 and c == '|' and i + 1 < remaining.len) {
                        const next_char = remaining[i + 1];
                        // |> is valid (void chaining), |* is valid (residual)
                        // | followed by space then word is invalid (branch must be on new line)
                        if (next_char == ' ') {
                            // Check if there's a word after the space (branch name)
                            const after_pipe = lexer.trim(remaining[i + 1 ..]);
                            if (after_pipe.len > 0 and after_pipe[0] != '>' and after_pipe[0] != '?') {
                                // `i` indexes `remaining`, a subslice of `line` —
                                // recover the `|`'s 1-based column by pointer offset.
                                const pipe_column = (@intFromPtr(remaining.ptr) - @intFromPtr(line.ptr)) + i + 1;
                                return self.fail(.PARSE001, self.current, @intCast(pipe_column), "Branch continuation '|' must start on a new line with proper indentation", .{});
                            }
                        }
                    }
                }
            }

            // Check if this line has an inline continuation (|> on same line)
            // This is needed for void event chaining: ~void_event() |> another_event()
            // Must skip |> inside string literals
            const has_inline_continuation = blk: {
                var j: usize = 0;
                var in_str = false;
                while (j < remaining.len) : (j += 1) {
                    const ch = remaining[j];
                    if (ch == '"' and (j == 0 or remaining[j - 1] != '\\')) {
                        in_str = !in_str;
                        continue;
                    }
                    if (!in_str and ch == '|' and j + 1 < remaining.len and remaining[j + 1] == '>') {
                        break :blk true;
                    }
                }
                break :blk false;
            };

            if (has_inline_continuation) {
                // Parse inline continuation from the same line
                continuations = try self.parseInlineContinuation(remaining, lexer.getIndent(line), head_line_idx);
            } else {
                // Parse regular multi-line continuations
                continuations = try self.parseContinuations(lexer.getIndent(line));
            }
        }

        // Check if this is an invocation of an implicit flow event
        const path_str = try self.pathToString(invocation.path);
        defer self.allocator.free(path_str);

        var final_invocation = invocation;
        var final_continuations = continuations;

        if (uses_implicit_flow) {
            // With {} syntax, we need to separate flow items from output continuations
            // and create the synthetic flow parameter
            if (self.registry.getEventType(path_str)) |event_type| {
                // Separate flow items from output continuations
                var flow_ast_items = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 4);
                var output_items = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 4);
                defer flow_ast_items.deinit(self.allocator);
                defer output_items.deinit(self.allocator);

                for (continuations) |cont| {
                    if (std.mem.eql(u8, cont.branch, "<flow_ast_item>")) {
                        try flow_ast_items.append(self.allocator, cont);
                    } else {
                        try output_items.append(self.allocator, cont);
                    }
                }

                // Create synthetic invocation with flow parameter
                final_invocation = try self.createImplicitFlowInvocation(invocation, try flow_ast_items.toOwnedSlice(self.allocator), event_type);

                // Use only the output continuations
                final_continuations = try output_items.toOwnedSlice(self.allocator);
            }
        } else if (uses_implicit_source) {
            // With {} syntax and Source parameter, add the captured text as source parameter
            if (self.registry.getEventType(path_str)) |event_type| {
                final_invocation = try self.createImplicitSourceInvocation(invocation, implicit_source_text.?, implicit_source_phantom_type, event_type);
                // continuations are already the output continuations from parseImplicitSourceBlock
            } else {
                // Event not in registry (happens during module imports when fail_fast=false)
                // Add source parameter with default name "source"
                final_invocation = try self.createImplicitSourceInvocationDefault(invocation, implicit_source_text.?, implicit_source_phantom_type);
            }
            // A `}: name |> ...` close binds the block's bare return (`fmt.blk { … }: f`).
            // Set it as the invocation's return_binding so the emitter threads the
            // value and the transform sees the bind (fmt.blk's return_binding branch).
            if (implicit_source_bind_name) |bn| {
                final_invocation.return_binding = bn;
            }
            self.allocator.free(implicit_source_text.?);
        } else if (self.registry.getEventType(path_str)) |event_type| {
            if (event_type.is_implicit_flow) {
                // Regular syntax - continuations become flow parameter
                final_invocation = try self.createImplicitFlowInvocation(invocation, continuations, event_type);
            }
        }

        // Duplicate annotations for the Flow (caller will free the original annotations)
        var flow_annotations = try self.allocator.alloc([]const u8, annotations.len);
        for (annotations, 0..) |ann, i| {
            flow_annotations[i] = try self.allocator.dupe(u8, ann);
        }

        // createImplicit* shallow-copies args into a new slice; drop the orphaned local slice
        // (and any variant not carried over) without freeing shared arg payloads.
        if (final_invocation.args.ptr != invocation.args.ptr and invocation.args.len > 0) {
            self.allocator.free(@constCast(invocation.args));
        }
        if (invocation.variant) |v| {
            if (final_invocation.variant == null or !std.mem.eql(u8, final_invocation.variant.?, v)) {
                self.allocator.free(v);
            }
        }

        return ast.Flow{
            .body = ast.rootSite(final_invocation, final_continuations, location),
            .annotations = flow_annotations,
            .pre_label = null, // Pre-label is handled in parseLabelAnchor
            .super_shape = null, // Will be set later for inline flows
            .location = location,
            .module = try self.allocator.dupe(u8, self.module_name),
        };
    }

    /// Check if content has an unescaped escape sequence like \n or \t
    /// Returns false for \\n (escaped backslash + n) which is valid in paths
    fn looksLikeZigCode(self: *Parser, content: []const u8) bool {
        _ = self;
        // Detect patterns that indicate Zig code rather than Koru event invocations
        // Note: We allow .{} and @as in ARGUMENTS — paren args (Expression
        // fields) and bare source blocks alike (`capture { total: @as(i32, 0) }`).
        // Both are data carried by the invocation, not flow plumbing. So the
        // check range stops at the first `(` OR `{`, whichever comes first.

        const paren_start = std.mem.indexOf(u8, content, "(");
        const brace_start = std.mem.indexOf(u8, content, "{");
        const args_start = if (paren_start) |p|
            (if (brace_start) |b| @min(p, b) else p)
        else
            brace_start;
        const check_range = if (args_start) |idx| content[0..idx] else content;

        // Check for @import, @as, etc. at the TOP LEVEL (not inside args)
        // This allows ~capture { total: @as(i32, 0) } while blocking ~@as(...)
        if (std.mem.indexOf(u8, check_range, "@import") != null or
            std.mem.indexOf(u8, check_range, "@as") != null or
            std.mem.indexOf(u8, check_range, "@field") != null)
        {
            return true;
        }

        // Check for print patterns with format strings and tuple args
        // Only flag these at TOP LEVEL (before first paren), not inside args
        // This allows valid event names like ~std.log() while blocking actual Zig logging
        if (std.mem.indexOf(u8, check_range, "log_debug(") != null or
            std.mem.indexOf(u8, check_range, "std.log.") != null or
            std.mem.indexOf(u8, check_range, "std.debug.") != null)
        {
            return true;
        }

        // NOTE: we deliberately do NOT flag string literals containing `\n`/`\t`
        // escapes. A string with an escape sequence is perfectly valid Koru — it
        // is just a string passed to an event (`print.ln("a\nb")`). The old
        // heuristic here rejected any positional string arg with `\n`/`\t` as
        // "Zig code", a false positive that keyed args (`print(text: "a\nb")`)
        // happened to dodge (it only matched `("`). Real Zig (`std.debug.print`,
        // `@import`, `@as`) is already caught by the checks above; an escape
        // sequence on its own is not evidence of host code. Regression:
        // 010_007_string_escape_in_flow_arg.

        return false;
    }

    fn parseFlowAstOrSourceArg(self: *Parser, field_name: []const u8, start_line: usize) anyerror!ast.Arg {
        // We're at a line like "field: {"
        // Need to consume lines until we find the closing }
        var content_lines = try std.ArrayList([]const u8).initCapacity(self.allocator, 16);
        defer content_lines.deinit(self.allocator);

        // Track the indentation of the closing brace
        var closing_brace_indent: ?usize = null;
        var start_idx = start_line + 1; // Start from line after the opening {

        while (start_idx < self.lines.len) : (start_idx += 1) {
            const line = self.lines[start_idx];
            const trimmed = lexer.trim(line);

            // Check if this line is just a closing brace
            if (std.mem.eql(u8, trimmed, "}") or std.mem.endsWith(u8, trimmed, "},")) {
                // Found the closing brace - record its indentation
                closing_brace_indent = lexer.getIndent(line);
                self.current = start_idx + 1; // Move past the closing brace
                break;
            }

            // Otherwise, this line is part of the content
            try content_lines.append(self.allocator, line);
        }

        // Now dedent the content based on the closing brace position
        const dedent_amount = closing_brace_indent orelse 0;
        var final_content = try std.ArrayList(u8).initCapacity(self.allocator, 512);
        defer final_content.deinit(self.allocator);

        for (content_lines.items, 0..) |line, i| {
            if (i > 0) try final_content.appendSlice(self.allocator, "\n");

            // Remove dedent_amount spaces from the beginning
            const line_indent = lexer.getIndent(line);
            const start_pos = @min(dedent_amount, line_indent);
            try final_content.appendSlice(self.allocator, line[start_pos..]);
        }

        const string_value = try final_content.toOwnedSlice(self.allocator);

        return ast.Arg{
            .name = try self.allocator.dupe(u8, field_name),
            .value = string_value,
        };
    }

    fn parseEventInvocation(self: *Parser, line: []const u8) anyerror!ast.Invocation {
        // Parse event invocation
        // Strip any `@label` jump anchor before parsing the invocation.
        var clean = lexer.withoutLabel(line);
        log_debug("[DEBUG] parseEventInvocation: input='{s}'\n", .{clean});

        // `/` is the sole namespace separator; reject the old `.`-namespace form.
        try self.rejectDotNamespace(clean, self.current - 1);

        // Detect Zig code patterns and report error
        if (self.looksLikeZigCode(clean)) {
            try self.reporter.addError(
                .PARSE001,
                self.current,
                0,
                "Zig code not allowed in flows. Flows are pure plumbing - use events for computation.",
                .{},
            );
            return error.ZigCodeInFlow;
        }
        // `~event(args): b |> ...`: bind the event's single `-> T` return value to
        // `b`, then continue with `|>`. The bind colon is the top-level `:` right
        // after the call's `)` (arg colons live inside the parens; a module
        // qualifier's `:` precedes the `(`). Strip `: b` so the rest of this parser
        // sees a plain `event(args) |> ...`, and stash the binding.
        var return_binding: ?[]const u8 = null;
        var return_binding_annotations: []const []const u8 = &[_][]const u8{};
        var return_destructure: []const ast.DestructureField = &.{};
        var return_destructure_named: bool = false;
        var stitched_clean: ?[]const u8 = null;
        defer if (stitched_clean) |s| self.allocator.free(s);
        bind_colon: {
            var paren_depth: i32 = 0;
            var brace_depth: i32 = 0;
            var idx: usize = 0;
            var in_str = false;
            var open_kind: enum { none, paren, brace } = .none;
            var close_pos: ?usize = null;
            while (idx < clean.len) : (idx += 1) {
                const c = clean[idx];
                if (c == '"' and (idx == 0 or clean[idx - 1] != '\\')) {
                    in_str = !in_str;
                    continue;
                }
                if (in_str) continue;
                if (open_kind == .none) {
                    // The head's first top-level opener: `event(` or `blk {`.
                    // A brace inside a paren head is argument data, not a block.
                    if (c == '(') {
                        open_kind = .paren;
                    } else if (c == '{') {
                        open_kind = .brace;
                    } else {
                        continue;
                    }
                }
                if (open_kind == .paren) {
                    if (c == '(') {
                        paren_depth += 1;
                    } else if (c == ')') {
                        paren_depth -= 1;
                        if (paren_depth == 0) {
                            close_pos = idx;
                            break;
                        }
                    }
                } else if (open_kind == .brace) {
                    if (c == '{') {
                        brace_depth += 1;
                    } else if (c == '}') {
                        brace_depth -= 1;
                        if (brace_depth == 0) {
                            close_pos = idx;
                            break;
                        }
                    }
                }
            }
            if (close_pos) |cp| {
                var j = cp + 1;
                while (j < clean.len and (clean[j] == ' ' or clean[j] == '\t')) : (j += 1) {}
                // `call(args) { block }: name` — the inline source block sits
                // between the `)` close and the bind colon; skip it so the
                // bind lands on `return_binding` exactly as `f(): name` does.
                // A `{` directly after `)` is never arg data (args live inside
                // the parens) — it is the block. (210-site twin: the multi-line
                // `}: name` close path in parseImplicitSourceBlock.)
                if (j < clean.len and clean[j] == '{') {
                    var bdepth: i32 = 0;
                    var in_str2 = false;
                    while (j < clean.len) : (j += 1) {
                        const c2 = clean[j];
                        if (c2 == '"' and (j == 0 or clean[j - 1] != '\\')) {
                            in_str2 = !in_str2;
                            continue;
                        }
                        if (in_str2) continue;
                        if (c2 == '{') bdepth += 1;
                        if (c2 == '}') {
                            bdepth -= 1;
                            if (bdepth == 0) break;
                        }
                    }
                    j += 1;
                    while (j < clean.len and (clean[j] == ' ' or clean[j] == '\t')) : (j += 1) {}
                }
                if (j < clean.len and clean[j] == ':') {
                    var k = j + 1;
                    while (k < clean.len and (clean[k] == ' ' or clean[k] == '\t')) : (k += 1) {}
                    // Bind-position shape-destructure: `~f(): { pos.x, label } |> ...`
                    // Brace-balance from `{`, parse the field list (same machinery as
                    // the branch-payload destructure), bind the return to a synthetic
                    // temp, and stitch out `: { ... }` so the rest sees a plain call.
                    // Named group `~f(): my:{ a: T }` binds `my` as the return and the
                    // braces carry a field list (schema mode), not a projection.
                    var group_name: ?[]const u8 = null;
                    var brace_at = k;
                    if (k < clean.len and clean[k] != '{') {
                        // Possible `name:` prefix before the brace.
                        var m = k;
                        while (m < clean.len and (std.ascii.isAlphanumeric(clean[m]) or clean[m] == '_' or clean[m] == '-')) : (m += 1) {}
                        if (m > k and m < clean.len and clean[m] == ':') {
                            var b2 = m + 1;
                            while (b2 < clean.len and (clean[b2] == ' ' or clean[b2] == '\t')) : (b2 += 1) {}
                            if (b2 < clean.len and clean[b2] == '{') {
                                const gn = clean[k..m];
                                if (!std.mem.eql(u8, gn, "_")) group_name = gn;
                                brace_at = b2;
                            }
                        }
                    }
                    if (brace_at < clean.len and clean[brace_at] == '{') {
                        k = brace_at;
                        var bdepth: i32 = 0;
                        var b = k;
                        var brace_end: ?usize = null;
                        while (b < clean.len) : (b += 1) {
                            if (clean[b] == '{') bdepth += 1;
                            if (clean[b] == '}') {
                                bdepth -= 1;
                                if (bdepth == 0) {
                                    brace_end = b;
                                    break;
                                }
                            }
                        }
                        const be = brace_end orelse {
                            return self.fail(
                                .PARSE001,
                                self.current,
                                0,
                                "unclosed '{{' in bind-position destructure (e.g. `~f(): {{ x, y }} |> ...`)",
                                .{},
                            );
                        };
                        return_destructure = try self.parseDestructureFields(lexer.trim(clean[k + 1 .. be]), 0, group_name != null);
                        if (group_name != null) return_destructure_named = true;
                        const temp_name = if (group_name) |gn|
                            try self.allocator.dupe(u8, gn)
                        else blk: {
                            const t = try std.fmt.allocPrint(self.allocator, "__ret_destr_{d}", .{self.destructure_ret_counter});
                            self.destructure_ret_counter += 1;
                            break :blk t;
                        };
                        return_binding = temp_name;
                        const before_colon = lexer.trim(clean[0..j]);
                        const after = lexer.trim(clean[be + 1 ..]); // "|> ..." or ""
                        const stitched = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ before_colon, after });
                        stitched_clean = stitched;
                        clean = stitched;
                        break :bind_colon;
                    }
                    var name_end = k;
                    while (name_end < clean.len and
                        (std.ascii.isAlphanumeric(clean[name_end]) or
                            clean[name_end] == '_' or clean[name_end] == '-')) : (name_end += 1)
                    {}
                    if (name_end == k) {
                        return self.fail(
                            .PARSE001,
                            self.current,
                            0,
                            "expected a binding name after `:` (e.g. `~greet(...): result |> ...`)",
                            .{},
                        );
                    }
                    try self.rejectLeadingUnderscoreBinding(clean[k..name_end], self.current, "binding");
                    return_binding = try self.allocator.dupe(u8, clean[k..name_end]);
                    // Optional binding annotations: `: r[mutable]` — the call-site twin
                    // of the branch-bind `| result r[mutable]` form. Capture them so the
                    // emitter can honor `[mutable]` (bind `var`, not `const`).
                    var rest_start = name_end;
                    if (name_end < clean.len and clean[name_end] == '[') {
                        const ann_close = std.mem.indexOfScalarPos(u8, clean, name_end, ']') orelse {
                            return self.fail(
                                .PARSE001,
                                self.current,
                                0,
                                "unterminated binding annotation; expected `]` (e.g. `~greet(...): r[mutable] |> ...`)",
                                .{},
                            );
                        };
                        const inner = clean[name_end + 1 .. ann_close];
                        var ann_list = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
                        errdefer {
                            for (ann_list.items) |a| self.allocator.free(@constCast(a));
                            ann_list.deinit(self.allocator);
                        }
                        var ann_it = std.mem.splitScalar(u8, inner, ',');
                        while (ann_it.next()) |tok| {
                            const t = lexer.trim(tok);
                            if (t.len == 0) continue;
                            try self.refuseCompilerMark(t, self.current, 0);
                            try ann_list.append(self.allocator, try self.allocator.dupe(u8, t));
                        }
                        return_binding_annotations = try ann_list.toOwnedSlice(self.allocator);
                        rest_start = ann_close + 1;
                    }
                    const before_colon = lexer.trim(clean[0..j]);
                    const rest = lexer.trim(clean[rest_start..]); // "|> ..." or ""
                    const stitched = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ before_colon, rest });
                    stitched_clean = stitched;
                    clean = stitched;
                }
            }
        }
        errdefer if (return_binding) |rb| self.allocator.free(rb);
        errdefer {
            for (return_binding_annotations) |a| self.allocator.free(@constCast(a));
            if (return_binding_annotations.len > 0) self.allocator.free(@constCast(return_binding_annotations));
        }

        // A top-level `->` with NO preceding `:` bind is the abandoned stray form
        // (`event() -> v`) — reject with the migration hint. A `->` that FOLLOWS a
        // `: bind` is the produce arm (`event(): v -> expr`), the twin of
        // `: v => construct`; it's handled below as a bare-return continuation, so
        // let it through. (The bind-strip above leaves the `-> expr` on `clean`.)
        //
        // `return_binding` is the HEAD call's bind, and the scan above only looks
        // just past the head's `)`. In a chain the bind that owns the arrow may sit
        // on a LATER step (`a() |> b() |> c(): v -> v`), where the head has none.
        // So the question is not whether this line is a chain — it is whether ANY
        // bind stands between the start of the line and the arrow. A chain with no
        // bind at all (`a() |> b() -> v`) is the stray form exactly as much as
        // `a() -> v` is: `v` names nothing either way, and letting it through
        // hands the host an undeclared identifier in generated code (210_185).
        if (return_binding == null) {
            if (indexOfTopLevelArrow(clean)) |arrow_at| {
                const bound_before_arrow = if (indexOfTopLevelBindColon(clean)) |bind_at|
                    bind_at < arrow_at
                else
                    false;
                if (!bound_before_arrow) {
                    return self.fail(
                        .PARSE001,
                        self.current,
                        0,
                        "bind a result with `:` not `->` (e.g. `~greet(...): result |> ...`) — `->` is the produce glyph",
                        .{},
                    );
                }
            }
        }

        // Find the first pipe that's not inside parentheses or braces
        var pipe_idx: ?usize = null;
        var paren_depth: i32 = 0;
        var brace_depth: i32 = 0;
        var in_string = false;
        var i: usize = 0;
        while (i < clean.len) : (i += 1) {
            const c = clean[i];
            if (c == '"' and (i == 0 or clean[i - 1] != '\\')) {
                in_string = !in_string;
            } else if (!in_string) {
                if (c == '(') paren_depth += 1;
                if (c == ')') paren_depth -= 1;
                if (c == '{') brace_depth += 1;
                if (c == '}') brace_depth -= 1;
                if (c == '|' and paren_depth == 0 and brace_depth == 0 and i > 0 and clean[i - 1] == ' ') {
                    pipe_idx = i - 1; // Point to the space before the pipe
                    break;
                }
            }
        }

        const invocation_part_full = if (pipe_idx) |idx| blk: {
            // `| name` mid-line after the head is a branch arm with nothing
            // to dispatch on — it used to truncate here silently and the
            // step ran unconditionally (oshun's every-label draw; 210_332).
            // Legal neighbours stay open: `|>` chains, `| ?`/`|*` arms, and
            // `| name` after `->`/`=>` (produce-tail arms, 420_008) or after
            // `}` (closed-block arms, 390_004).
            const rest = lexer.trim(clean[idx + 1 ..]);
            if (rest.len > 1 and rest[0] == '|' and rest[1] != '>') {
                const arm_head = lexer.trim(rest[1..]);
                if (arm_head.len > 0 and arm_head[0] != '>' and arm_head[0] != '?' and arm_head[0] != '*') {
                    const head_t = lexer.trim(clean[0..idx]);
                    const legal_context = std.mem.endsWith(u8, head_t, "}") or
                        indexOfTopLevelHeadArrow(head_t) != null;
                    if (!legal_context) {
                        var w: usize = 0;
                        while (w < arm_head.len and (std.ascii.isAlphanumeric(arm_head[w]) or arm_head[w] == '_')) w += 1;
                        const col = if (@intFromPtr(clean.ptr) >= @intFromPtr(line.ptr) and
                            @intFromPtr(clean.ptr) < @intFromPtr(line.ptr) + line.len)
                            (@intFromPtr(clean.ptr) - @intFromPtr(line.ptr)) + idx + 2
                        else
                            idx + 2;
                        return self.failWithHint(.PARSE001, self.current, @intCast(col), "branch arm '| {s}' written mid-line — branch arms open on their own line", .{arm_head[0..w]}, "a `| name` arm dispatches on the step it follows; put it on a new line indented under that step. A same-line next step chains with `|>`.", .{});
                    }
                }
            }
            break :blk clean[0..idx];
        } else
            clean;

        // The invocation HEAD ends at the first top-level construct/produce arrow
        // (`=> ctor` / `-> expr`). A bare-return bind (`head(): r => final { r }`)
        // leaves the arrow tail glued onto `clean` after the `: r` strip; the
        // caller re-parses that tail into a continuation, so the head parse must
        // stop at the arrow. Without this, the braced constructor payload's `{`
        // trips the source-block detection below and hijacks the parse — freeing
        // the head's args into an undefined AST (SIGSEGV in the serializer;
        // pinned by 100_085). The braceless twin has no `{` and never hit it.
        const invocation_part = if (indexOfTopLevelHeadArrow(invocation_part_full)) |he|
            lexer.trim(invocation_part_full[0..he])
        else
            invocation_part_full;

        // Check for Source block syntax: eventName <Type>{ ... }
        // `<Type>` is attached to the SOURCE-OPENING `{` (the first top-level
        // brace). Scanning the whole invocation for `>{` claims HTML
        // `<h1>{{ interp }}` as typed source — `h1>{{` is that substring —
        // and glues the real opener onto the event name (`fmt.blk {`).
        // Ward's dashboard is this shape (350_022).
        const source_block_marker: ?usize = if (findTopLevelBrace(invocation_part)) |b_idx|
            if (b_idx > 0 and invocation_part[b_idx - 1] == '>') b_idx - 1 else null
        else
            null;
        log_debug("[DEBUG] parseEventInvocation: source_block_marker={?d} invocation_part='{s}'\n", .{ source_block_marker, invocation_part });

        if (source_block_marker) |marker_idx| {
            // `ev <T>{ … }` is removed — the call site echoed a tag the
            // parameter already declares. Declare it once on the param
            // (`source: Source[T]`) and invoke with a bare `{ }`.
            const angle_idx = std.mem.lastIndexOf(u8, invocation_part[0 .. marker_idx + 1], "<");
            const tag = if (angle_idx) |a| lexer.trim(invocation_part[a + 1 .. marker_idx]) else "?";
            return self.fail(
                .PARSE001,
                self.current,
                0,
                "a typed source block `<{s}>{{` was removed — the tag is declared on the parameter (`source: Source[{s}]`); invoke with a bare `{{ }}`",
                .{ tag, tag },
            );
        }


        // Check for bare source block: eventName { ... } (no type annotation)
        // Must check BEFORE regular invocation parsing
        const bare_brace_idx = findTopLevelBrace(invocation_part);
        if (bare_brace_idx != null) {
            const b_idx = bare_brace_idx.?;
            const before_brace = lexer.trim(invocation_part[0..b_idx]);

            // Find the closing brace
            const close_brace_idx = lexer.findMatchingBrace(invocation_part, b_idx);
            if (close_brace_idx == null) {
                return self.fail(
                    .PARSE001,
                    self.current,
                    0,
                    "Source block missing closing brace",
                    .{},
                );
            }

            const source_text = lexer.trim(invocation_part[b_idx + 1 .. close_brace_idx.?]);

            // Parse the base invocation (before the brace) via the normal path so that
            // expr-remapping, expression_value capture, and all other arg processing
            // happens correctly. before_brace has no { so this won't recurse.
            var base_invocation = try self.parseEventInvocation(before_brace);
            errdefer base_invocation.deinit(self.allocator);

            // Build path string for registry lookup
            const path_str = try self.pathToString(base_invocation.path);
            defer self.allocator.free(path_str);

            // Look up event type
            if (self.registry.getEventType(path_str)) |event_type| {
                // Create invocation with implicit Source parameter (no phantom type)
                var result = try self.createImplicitSourceInvocation(base_invocation, source_text, null, event_type);
                if (base_invocation.args.len > 0) {
                    self.allocator.free(@constCast(base_invocation.args));
                }
                // The source-block path REBUILDS the invocation from the head
                // recursion; the `: name` bind collected above does not ride
                // base_invocation (the head has none) and must be re-attached
                // or the bare return is silently unbound (fmt.blk chain steps).
                if (return_binding) |rb| {
                    result.return_binding = rb;
                    result.return_binding_annotations = return_binding_annotations;
                }
                return result;
            } else {
                // Event not found in registry - create source arg manually
                var args = try std.ArrayList(ast.Arg).initCapacity(self.allocator, base_invocation.args.len + 1);
                for (base_invocation.args) |arg| {
                    try args.append(self.allocator, arg);
                }
                const source_obj = try self.allocator.create(ast.Source);
                source_obj.* = ast.Source{
                    .text = try self.allocator.dupe(u8, source_text),
                    .location = self.getCurrentLocation(),
                    .phantom_type = null,
                    .scope = ast.CapturedScope{ .bindings = &[_]ast.ScopeBinding{} },
                };
                try args.append(self.allocator, ast.Arg{
                    .name = try self.allocator.dupe(u8, "source"),
                    .value = try self.allocator.dupe(u8, source_text),
                    .source_value = source_obj,
                });
                if (base_invocation.args.len > 0) {
                    self.allocator.free(@constCast(base_invocation.args));
                }
                return ast.Invocation{
                    .path = base_invocation.path,
                    .args = try args.toOwnedSlice(self.allocator),
                    .variant = base_invocation.variant,
                    // Re-attach the `: name` bind (see the registry path above):
                    // the rebuild drops it from base_invocation.
                    .return_binding = return_binding,
                    .return_binding_annotations = return_binding_annotations,
                };
            }
        }

        // Regular invocation without Source block
        // Find arguments in just the invocation part
        // |variant suffix can sit AFTER the args as well as before them
        // (`~std/kernel:init(Body)|gpu` — the 210_140 swallow: only the
        // pre-paren form `blur|gpu` was split, so a variant tag on a source-
        // block transform invocation vanished without a diagnostic).
        //
        // The variant token is opaque and greedy: `|` takes everything up to
        // the next top-level whitespace or `:` (the bind delimiter). Parens
        // and brackets inside it balance, so `zig(godot)` is one token and
        // its contents are never analyzed. Whitespace then separates the
        // variant from what follows — a spaced arg list `f|zig(godot) (x: 1)`
        // or a result bind `f(x)|zig(godot): r`, both of which live in the
        // tail the head scan could not see past the `|`.
        const variant_pipe = findTopLevelVariantPipe(invocation_part);
        const invocation_head = if (variant_pipe) |vp| lexer.trim(invocation_part[0..vp]) else invocation_part;

        var variant: ?[]const u8 = null;
        var variant_args_str: ?[]const u8 = null;
        var variant_tail: []const u8 = "";
        if (variant_pipe) |vp| {
            var vend = vp + 1;
            var vdepth: i32 = 0;
            while (vend < invocation_part.len) : (vend += 1) {
                const c = invocation_part[vend];
                // `(` opens the arg list — never legal inside a variant name, so
                // `f|lean(x: 1)` is variant `lean` + args, not a name with parens.
                if (c == '(') break;
                if (vdepth == 0 and (c == ' ' or c == '\t' or c == ':' or c == '{' or c == ')')) break;
                if (c == '[') vdepth += 1;
                if (c == ']') vdepth -= 1;
            }
            const variant_str = lexer.trim(invocation_part[vp + 1 .. vend]);
            if (variant_str.len > 0) {
                variant = try self.allocator.dupe(u8, variant_str);
            }
            variant_tail = lexer.trim(invocation_part[vend..]);
        }
        errdefer if (variant) |v| self.allocator.free(v);

        // What follows the variant token: a spaced arg list `(…)`
        // (`f|zig(godot) (x: 1)`) and/or a result bind (`f(x)|zig(godot): r`
        // — the head's bind strip cannot see past the `|`). Anything else
        // that survived to the tail is a refusal, not a silent drop.
        if (variant_tail.len > 0 and variant_tail[0] == '(') {
            var tdepth: i32 = 1;
            var tend: usize = 1;
            var tquote: u8 = 0;
            while (tend < variant_tail.len and tdepth > 0) : (tend += 1) {
                const ch = variant_tail[tend];
                if (tquote != 0) {
                    if (ch == '\\') {
                        tend += 1;
                    } else if (ch == tquote) {
                        tquote = 0;
                    }
                    continue;
                }
                switch (ch) {
                    '"', '\'' => tquote = ch,
                    '(' => tdepth += 1,
                    ')' => tdepth -= 1,
                    else => {},
                }
            }
            if (tdepth != 0) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "unbalanced parentheses in invocation arguments",
                    .{},
                );
            }
            variant_args_str = variant_tail[0..tend];
            variant_tail = lexer.trim(variant_tail[tend..]);
        }
        if (variant_tail.len > 0 and variant_tail[0] == ':') {
            var k2: usize = 1;
            while (k2 < variant_tail.len and (variant_tail[k2] == ' ' or variant_tail[k2] == '\t')) : (k2 += 1) {}
            var name_end = k2;
            while (name_end < variant_tail.len and
                (std.ascii.isAlphanumeric(variant_tail[name_end]) or
                    variant_tail[name_end] == '_' or variant_tail[name_end] == '-')) : (name_end += 1)
            {}
            if (name_end == k2) {
                return self.fail(
                    .PARSE001,
                    self.current,
                    0,
                    "expected a binding name after `:` (e.g. `~greet(...)|variant: result |> ...`)",
                    .{},
                );
            }
            if (return_binding != null) {
                return self.fail(
                    .PARSE001,
                    self.current,
                    0,
                    "two result bindings on one invocation — bind once: `f(...)|variant: name`",
                    .{},
                );
            }
            try self.rejectLeadingUnderscoreBinding(variant_tail[k2..name_end], self.current, "binding");
            return_binding = try self.allocator.dupe(u8, variant_tail[k2..name_end]);
            if (name_end < variant_tail.len and variant_tail[name_end] == '[') {
                const ann_close = std.mem.indexOfScalarPos(u8, variant_tail, name_end, ']') orelse {
                    return self.fail(
                        .PARSE001,
                        self.current,
                        0,
                        "unterminated binding annotation; expected `]` (e.g. `~greet(...)|variant: r[mutable] |> ...`)",
                        .{},
                    );
                };
                const inner = variant_tail[name_end + 1 .. ann_close];
                var ann_list = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
                errdefer {
                    for (ann_list.items) |a| self.allocator.free(@constCast(a));
                    ann_list.deinit(self.allocator);
                }
                var ann_it = std.mem.splitScalar(u8, inner, ',');
                while (ann_it.next()) |tok| {
                    const t = lexer.trim(tok);
                    if (t.len == 0) continue;
                    try ann_list.append(self.allocator, try self.allocator.dupe(u8, t));
                }
                return_binding_annotations = try ann_list.toOwnedSlice(self.allocator);
                variant_tail = lexer.trim(variant_tail[ann_close + 1 ..]);
            } else {
                variant_tail = lexer.trim(variant_tail[name_end..]);
            }
        }
        if (variant_tail.len > 0 and variant_tail[0] != '{') {
            return self.fail(
                .PARSE001,
                self.current,
                1,
                "unexpected text after |variant — args follow it spaced (`f|zig(godot) (x: 1)`), a bind follows `:` (`f(x)|zig(godot): r`)",
                .{},
            );
        }

        const paren_idx = std.mem.indexOf(u8, invocation_head, "(");

        const raw_path_str = if (paren_idx) |idx|
            lexer.trim(invocation_head[0..idx])
        else
            lexer.trim(invocation_head);
        const path_str = raw_path_str;

        try self.rejectDotNamespace(path_str, self.current - 1);
        var parsed_path = try lexer.parseQualifiedPath(self.allocator, path_str, ast);
        errdefer parsed_path.deinit(self.allocator);

        // Parse arguments if present
        var args = try std.ArrayList(ast.Arg).initCapacity(self.allocator, 8);
        defer args.deinit(self.allocator);

        if (paren_idx) |idx| {
            // Find the matching closing parenthesis for this opening one.
            // QUOTE-AWARE: parens inside string/char literals ("(" / '(') are
            // text, not structure — a quote-blind scan loses `if(c == '(')`
            // (pinned by 210_122). Backslash escapes honored inside quotes.
            var depth: usize = 1;
            var args_end = idx + 1;
            var quote: u8 = 0; // 0 = not in a literal; otherwise the delimiter
            while (args_end < invocation_part.len and depth > 0) : (args_end += 1) {
                const ch = invocation_part[args_end];
                if (quote != 0) {
                    if (ch == '\\') {
                        args_end += 1; // skip the escaped char
                    } else if (ch == quote) {
                        quote = 0;
                    }
                    continue;
                }
                switch (ch) {
                    '"', '\'' => quote = ch,
                    '(' => depth += 1,
                    ')' => depth -= 1,
                    else => {},
                }
            }

            if (depth != 0) {
                // Unbalanced args are a USER error — never silently drop them
                // (the old behavior compiled `if(c == '(')` with EMPTY args).
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "unbalanced parentheses in invocation arguments",
                    .{},
                );
            }

            if (depth == 0) {
                const args_str = invocation_part[idx..args_end];
                const parsed_args = try self.parseArgsReported(args_str);
                defer self.allocator.free(parsed_args);

                try self.checkRedundantPunning(parsed_args, self.current);

                // Transfer ownership of the strings to the AST
                for (parsed_args) |arg| {
                    // Reject Zig-style struct syntax in parameter values: name: .{ .field = value }
                    // Koru uses named parameters: name: value — not anonymous struct literals
                    if (lexer.startsWith(arg.value, ".{")) {
                        return self.fail(
                            .PARSE003,
                            self.current,
                            1,
                            "Zig-style struct syntax '.{{' is not valid in Koru parameter values — pass fields as named parameters instead",
                            .{},
                        );
                    }

                    var ast_arg = ast.Arg{
                        .name = arg.name,
                        .value = arg.value,
                        .phantom_type = arg.phantom_type,
                        .had_explicit_label = arg.had_explicit_label,
                    };
                    tryParseArgExpression(self.allocator, &ast_arg);
                    try args.append(self.allocator, ast_arg);
                }
            }
        }

        // Args that followed the variant token (`f|zig(godot) (x: 1)`) merge
        // with any head args — but not both: `f(a)|v (b)` has two lists and
        // no rule to order them, so it refuses instead of guessing.
        if (variant_args_str) |vas| {
            if (args.items.len > 0) {
                return self.fail(
                    .PARSE001,
                    self.current,
                    1,
                    "arg list on both sides of |variant — put them before it (`f(a)|v`) or after it spaced (`f|v (a)`), not both",
                    .{},
                );
            }
            const tail_args = try self.parseArgsReported(vas);
            defer self.allocator.free(tail_args);
            try self.checkRedundantPunning(tail_args, self.current);
            for (tail_args) |arg| {
                if (lexer.startsWith(arg.value, ".{")) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "Zig-style struct syntax '.{{' is not valid in Koru parameter values — pass fields as named parameters instead",
                        .{},
                    );
                }
                var ast_arg = ast.Arg{
                    .name = arg.name,
                    .value = arg.value,
                    .phantom_type = arg.phantom_type,
                    .had_explicit_label = arg.had_explicit_label,
                };
                tryParseArgExpression(self.allocator, &ast_arg);
                try args.append(self.allocator, ast_arg);
            }
        }

        // Handle implicit `expr` parameter for Expression fields
        // Similar to how `source` works for Source fields
        if (args.items.len > 0) {
            const full_path_str = try self.pathToString(parsed_path);
            defer self.allocator.free(full_path_str);

            if (self.registry.getEventType(full_path_str)) |event_type| {
                if (event_type.input_shape) |input_shape| {
                    // Find if there's an 'expr' field with is_expression=true
                    var has_implicit_expr = false;
                    for (input_shape.fields) |field| {
                        if (std.mem.eql(u8, field.name, "expr") and field.is_expression) {
                            has_implicit_expr = true;
                            break;
                        }
                    }

                    if (has_implicit_expr) {
                        // Check each arg - if its name doesn't match any field, remap to 'expr'
                        // This handles Expression params where the lexer extracted a partial name
                        // from dotted expressions (e.g., "d.value > 10" -> name="value > 10")
                        // Only ONE arg can be implicitly mapped to 'expr'
                        var remapped_expr = false;
                        for (args.items) |*arg| {
                            if (remapped_expr) break;
                            // Skip if already explicitly named 'expr'
                            if (std.mem.eql(u8, arg.name, "expr")) continue;

                            // Check if this arg name matches any field in the event
                            var matches_field = false;
                            for (input_shape.fields) |field| {
                                if (std.mem.eql(u8, field.name, arg.name)) {
                                    matches_field = true;
                                    break;
                                }
                            }

                            if (!matches_field) {
                                // Arg doesn't match any field - remap to implicit 'expr' parameter
                                self.allocator.free(arg.name);
                                arg.name = try self.allocator.dupe(u8, "expr");
                                remapped_expr = true;
                            }
                        }
                    }

                    // Now capture scope for any Expression args
                    for (args.items) |*arg| {
                        // Check if this arg matches an is_expression field
                        for (input_shape.fields) |field| {
                            if (std.mem.eql(u8, field.name, arg.name) and field.is_expression) {
                                // Capture scope bindings from context stack
                                const captured_scope = try self.captureContextScope();

                                const expression_value = try self.allocator.create(ast.CapturedExpression);
                                expression_value.* = ast.CapturedExpression{
                                    .text = try self.allocator.dupe(u8, arg.value),
                                    .location = self.getCurrentLocation(),
                                    .scope = captured_scope,
                                };

                                arg.expression_value = expression_value;
                                break;
                            }
                        }
                    }
                }
            }
        }

        const result_invocation = ast.Invocation{
            .path = parsed_path,
            .args = try args.toOwnedSlice(self.allocator),
            .variant = variant,
            .return_binding = return_binding,
            .return_binding_annotations = return_binding_annotations,
            .return_destructure = return_destructure,
            .return_destructure_named = return_destructure_named,
        };
        return_binding = null; // ownership transferred; disarm the errdefer
        return_binding_annotations = &[_][]const u8{}; // ownership transferred; disarm the errdefer
        return_destructure = &.{}; // ownership transferred
        return result_invocation;
    }

    // Parses ~event = ... syntax. Returns either:
    //   Item{ .immediate_impl = ... } for branch constructor bodies
    //   Item{ .flow = Flow{ .impl_of = event_path, ... } } for flow bodies
    /// Duplicate caller-owned annotations for attachment to a produced item
    /// (the caller frees its originals after the parse call returns).
    fn dupeAnnotations(self: *Parser, annotations: [][]const u8) ![]const []const u8 {
        if (annotations.len == 0) return &.{};
        const out = try self.allocator.alloc([]const u8, annotations.len);
        for (annotations, 0..) |ann, i| out[i] = try self.allocator.dupe(u8, ann);
        return out;
    }

    /// The shared flow-item tail: every path that ends "invocation + parsed
    /// continuations → ast.Item.flow" builds the same record — rootSite body,
    /// pre-label, impl path/variant, duped annotations, line location, module.
    fn flowItem(
        self: *Parser,
        invocation: ast.Invocation,
        continuations: []const ast.Continuation,
        pre_label: ?[]const u8,
        event_path: ast.DottedPath,
        impl_variant: ?[]const u8,
        annotations: [][]const u8,
        line_idx: usize,
        indent: usize,
    ) !ast.Item {
        const loc = self.getLineLocation(line_idx, indent);
        return ast.Item{ .flow = .{
            .body = ast.rootSite(invocation, continuations, loc),
            .pre_label = pre_label,
            .impl_of = event_path,
            .impl_variant = impl_variant,
            .annotations = try self.dupeAnnotations(annotations),
            .is_impl = event_path.module_qualifier != null,
            .location = loc,
            .module = try self.allocator.dupe(u8, self.module_name),
        } };
    }

    fn parseSubflowImpl(self: *Parser, annotations: [][]const u8) !ast.Item {
        // Indent of the definition line, captured before the body consumes it.
        // In a `.k` the top-level loop has already rewritten this line as
        // `~<trimmed>`, so it reads 0 — which is what a top-level construct's
        // indent is anyway.
        const def_indent = if (self.current < self.lines.len)
            lexer.getIndent(self.lines[self.current])
        else
            0;
        var item = try self.parseSubflowImplBody(annotations);
        self.rejectStrayIndentedBodyLine(def_indent) catch |err| {
            item.deinit(self.allocator);
            return err;
        };
        return item;
    }

    /// A line whose glyph only makes sense as a continuation: `|` (arm or
    /// `|>` step) or `!` (obligation arm — `! name`, `! ?name`, `!?`; `!=`/
    /// `!x()` host text never matches outside pure `.k`, where every `!` line
    /// is Koru). Reaching the top-level loop on one of these means nothing
    /// claimed it — the stray KORU010 names.
    fn isStrayContinuationLine(self: *Parser, line: []const u8) bool {
        const t = lexer.trim(line);
        if (t.len == 0) return false;
        if (t[0] == '|') return true;
        return t[0] == '!' and
            (self.is_k or (t.len > 1 and (t[1] == ' ' or t[1] == '\t' or t[1] == '?')));
    }

    /// The line sitting where a continuation would sit — indented under a
    /// subflow definition — but carrying no continuation glyph. Koru sequences
    /// a body with `|>`; listing statements is not a body form, so nothing
    /// claims this line.
    ///
    /// Unclaimed, it is silently REHOMED: a `.k` promotes it to a top-level
    /// construct (it runs at program start, not when the subflow is called), a
    /// `.kz` hands it to the host verbatim (it surfaces later as a Zig parse
    /// error pointing at generated code). Both spellings lose the author's line.
    /// Refuse it here instead, at the line as written.
    fn rejectStrayIndentedBodyLine(self: *Parser, def_indent: usize) !void {
        if (self.current >= self.lines.len) return;
        const line = self.lines[self.current];
        const trimmed = lexer.trim(line);
        // A blank line closes the body; a comment is the chain-comment rule's
        // business (KORU010, chainCommentDisposition).
        if (trimmed.len == 0) return;
        if (lexer.isCommentLine(line)) return;
        // Not indented INTO the body — it is a sibling construct, which is legal.
        if (lexer.getIndent(line) <= def_indent) return;
        // `|`, `|>` and `!` are continuation glyphs: parseContinuations took
        // every one it recognised, and rejects the rest with its own diagnostic.
        // `~` re-enters Koru explicitly and opens a construct of its own.
        if (trimmed[0] == '|' or trimmed[0] == '!' or trimmed[0] == '~') return;
        return self.failWithHint(
            .KORU010,
            self.current + 1,
            lexer.getIndent(line) + 1,
            "line is indented into a subflow body but is not a continuation of it",
            .{},
            "Koru sequences a body with `|>`, not by listing lines. Chain it onto the step above (`… |> {s}`), or dedent it so it reads as the separate flow it would otherwise silently become.",
            .{trimmed},
        );
    }

    fn parseSubflowImplBody(self: *Parser, annotations: [][]const u8) !ast.Item {
        try self.expectNotEOF("unexpected end of file while parsing subflow implementation");

        const line = self.lines[self.current];
        const head_line_idx = self.current;
        self.current += 1;

        // Parse: ~event.name = ... or ~module:event = ...
        var after_tilde = lexer.trim(line[1..]);

        // Skip past a leading annotation block — the caller (parseKoruConstruct)
        // already parsed it and hands it in via `annotations`. Without this skip
        // the bracket text leaks INTO the impl path segment (`~[comptime]
        // countdown = ...` registered the subflow as "[comptime] countdown"),
        // mangling the name every later resolution looks up.
        if (std.mem.startsWith(u8, after_tilde, "[")) {
            if (std.mem.indexOf(u8, after_tilde, "]")) |close_pos| {
                after_tilde = lexer.trim(after_tilde[close_pos + 1 ..]);
            }
        }

        // `~event -> expr` : bare-return impl (the `->` twin of `=>`). Returns the
        // event's single unnamed `-> T` value directly — no branch name, no tag.
        if (findTopLevelEquals(after_tilde) == null) {
            if (indexOfTopLevelArrow(after_tilde)) |arrow_idx| {
                const ep_str = lexer.trim(after_tilde[0..arrow_idx]);
                const expr = lexer.trim(after_tilde[arrow_idx + 2 ..]);
                if (expr.len == 0) {
                    try self.reporter.addError(
                        .PARSE003,
                        self.current,
                        1,
                        "bare-return impl requires an expression after `->` (e.g. `~double -> a * 2`)",
                        .{},
                    );
                    return error.InvalidSyntax;
                }
                try self.rejectDotNamespace(ep_str, head_line_idx);
                var ep = try lexer.parseQualifiedPath(self.allocator, ep_str, ast);
                errdefer ep.deinit(self.allocator);
                try self.rejectUnspellableDeclName(head_line_idx, ep, "impl", true);
                return ast.Item{ .immediate_impl = .{
                    .event_path = ep,
                    .value = .{
                        .branch_name = try self.allocator.dupe(u8, ""),
                        .fields = &.{},
                        .plain_value = try self.allocator.dupe(u8, expr),
                        .has_expressions = true,
                        .is_bare_return = true,
                    },
                    .annotations = try self.dupeAnnotations(annotations),
                    .location = self.getLineLocation(head_line_idx, lexer.getIndent(line)),
                    .module = try self.allocator.dupe(u8, self.module_name),
                    .is_impl = ep.module_qualifier != null,
                } };
            }
        }

        const eq_idx = findTopLevelEquals(after_tilde) orelse {
            try self.reporter.addError(
                .PARSE003,
                self.current,
                1,
                "subflow implementation requires '=' (e.g., ~greet = delegate())",
                .{},
            );
            return error.InvalidSyntax;
        };

        const raw_event_path_str = lexer.trim(after_tilde[0..eq_idx]);

        // Split off optional |variant suffix (e.g. ~greet|en = ...). Variant is
        // a property of this subflow declaration — symmetric with proc-side
        // |variant tags, lives on Flow.impl_variant on the AST side.
        const variant_pipe_idx = lexer.findTopLevelVariantPipe(raw_event_path_str);
        const event_path_str = if (variant_pipe_idx) |i|
            lexer.trim(raw_event_path_str[0..i])
        else
            raw_event_path_str;
        const impl_variant: ?[]const u8 = if (variant_pipe_idx) |i|
            try self.allocator.dupe(u8, lexer.trim(raw_event_path_str[i + 1 ..]))
        else
            null;
        if (impl_variant) |iv| {
            if (std.mem.indexOfAny(u8, iv, "()")) |_| {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "variant names cannot contain parentheses — write the qualifier in brackets: `|zig[optimized]`, not `|zig(optimized)`",
                    .{},
                );
            }
        }

        try self.rejectDotNamespace(event_path_str, head_line_idx);
        const event_path = try lexer.parseQualifiedPath(self.allocator, event_path_str, ast);
        try self.rejectUnspellableDeclName(head_line_idx, event_path, "impl", true);

        // `=>` (construct glyph) introduces an immediate branch construction;
        // a plain `=` opens an implementation flow. The glyph is authoritative.
        const is_arrow = eq_idx + 1 < after_tilde.len and after_tilde[eq_idx + 1] == '>';
        const body_start = if (is_arrow) eq_idx + 2 else eq_idx + 1;
        const body_str = lexer.trim(after_tilde[body_start..]);

        // A `[` opening the body is an annotation written in the wrong seat:
        // it falls into the head path and glues onto the callee name
        // (`route = [with]m:f()` compiles a tor literally named "[with]m:f").
        // Annotations on a subflow impl go before the name.
        if (body_str.len > 0 and body_str[0] == '[') {
            const close = std.mem.indexOfScalar(u8, body_str, ']') orelse body_str.len;
            return self.failWithHint(
                .PARSE003,
                head_line_idx + 1,
                lexer.getIndent(line) + eq_idx + 3,
                "annotation '[{s}]' after '=' attaches to nothing — annotations on a subflow impl go before the name",
                .{body_str[1..close]},
                "write '[{s}]{s} = …' — the impl carries the annotation and the head call it names supplies the open vocabulary",
                .{ body_str[1..close], event_path_str },
            );
        }

        // Check if it's a branch constructor (immediate return syntax)
        if (body_str.len > 0) {
            // Reject Zig-style struct syntax: .{ .field = value }
            // Koru uses: branch_name { field: value }
            if (lexer.startsWith(body_str, ".{")) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "Zig-style struct syntax '.{{' is not valid Koru — use 'branch_name {{ field: value }}' instead",
                    .{},
                );
            }

            // Check for branch constructor pattern: word followed by {
            const brace_idx = std.mem.indexOf(u8, body_str, "{");
            if (brace_idx) |b_idx| {
                const before_brace = lexer.trim(body_str[0..b_idx]);
                // `=>` body with `name {` → immediate branch constructor.
                if (is_arrow and std.mem.indexOf(u8, before_brace, ".") == null and
                    !std.mem.containsAtLeast(u8, before_brace, 1, "("))
                {
                    // It's an immediate branch constructor!
                    // Check if we have closing brace on same line
                    const closing_idx = std.mem.lastIndexOf(u8, body_str, "}");

                    if (closing_idx != null and closing_idx.? > b_idx) {
                        // Single-line, complete branch constructor
                        const branch_constructor = try self.parseBranchConstructorWithContext(body_str);
                        return try self.immediateImplItem(event_path, branch_constructor, annotations, head_line_idx, line);
                    } else {
                        // Multi-line branch constructor starting on this line
                        var constructor_content = try std.ArrayList(u8).initCapacity(self.allocator, 256);
                        defer constructor_content.deinit(self.allocator);

                        // Add the content from the first line
                        try constructor_content.appendSlice(self.allocator, body_str);
                        try constructor_content.append(self.allocator, ' ');

                        // Track brace depth (already have one open brace)
                        var brace_depth: i32 = 1;

                        try self.collectBracedLines(&constructor_content, &brace_depth, .constructor);

                        // Parse the complete constructor
                        const branch_constructor = try self.parseBranchConstructorWithContext(constructor_content.items);
                        return try self.immediateImplItem(event_path, branch_constructor, annotations, head_line_idx, line);
                    }
                }
            }

            // Check for braceless branch constructor: just identifier or identifier + expression
            // Pattern: no { no () no : means it could be a braceless branch constructor
            const has_brace = std.mem.indexOf(u8, body_str, "{") != null;
            const has_parens = std.mem.indexOf(u8, body_str, "(") != null;
            const has_colon = std.mem.indexOf(u8, body_str, ":") != null;

            if (is_arrow and !has_brace and !has_parens and !has_colon) {
                const first_space = std.mem.indexOfAny(u8, body_str, &[_]u8{ ' ', '\t' });
                const branch_name = if (first_space) |idx| lexer.trim(body_str[0..idx]) else body_str;

                if (branch_name.len > 0 and isValidIdentifier(branch_name)) {
                    // Braceless branch constructor!
                    if (first_space) |idx| {
                        // Has expression: "ok expr"
                        const expr_part = lexer.trim(body_str[idx..]);
                        return ast.Item{ .immediate_impl = .{
                            .event_path = event_path,
                            .value = .{
                                .branch_name = try self.allocator.dupe(u8, branch_name),
                                .fields = &.{},
                                .plain_value = try self.allocator.dupe(u8, expr_part),
                                .has_expressions = true,
                            },
                            .annotations = try self.dupeAnnotations(annotations),
                            .location = self.getLineLocation(head_line_idx, lexer.getIndent(line)),
                            .module = try self.allocator.dupe(u8, self.module_name),
                            .is_impl = event_path.module_qualifier != null,
                        } };
                    } else {
                        // Just branch name: "ok"
                        return ast.Item{ .immediate_impl = .{
                            .event_path = event_path,
                            .value = .{
                                .branch_name = try self.allocator.dupe(u8, branch_name),
                                .fields = &.{},
                                .plain_value = null,
                                .has_expressions = false,
                            },
                            .annotations = try self.dupeAnnotations(annotations),
                            .location = self.getLineLocation(head_line_idx, lexer.getIndent(line)),
                            .module = try self.allocator.dupe(u8, self.module_name),
                            .is_impl = event_path.module_qualifier != null,
                        } };
                    }
                }
            }

            // Otherwise parse as normal flow with invocation
            // Push in_subflow_impl context to allow full expressions in branch constructors
            try self.context_stack.append(self.allocator, .in_subflow_impl);
            defer _ = self.context_stack.pop();

            // A leading `#name` is a pre-invocation label anchor on the subflow
            // RHS (`~spin = #loop step(...)`) — same shape as the top-level
            // `#label event(...)` form, carried on Flow.pre_label.
            var sub_pre_label: ?[]const u8 = null;
            var inv_str = body_str;
            if (lexer.startsWith(inv_str, "#")) {
                if (std.mem.indexOfAny(u8, inv_str, " \t")) |sp| {
                    const lbl = inv_str[1..sp];
                    if (lbl.len > 0 and isValidIdentifier(lbl)) {
                        sub_pre_label = try self.allocator.dupe(u8, lbl);
                        inv_str = lexer.trim(inv_str[sp + 1 ..]);
                    }
                }
            }

            // A source block may OPEN on the subflow-definition line and close on
            // a later one (`run = std/io:print.blk {` … `}`), which leaves the
            // definition line itself brace-unbalanced. Stitch the following lines
            // on until the braces close, or parseEventInvocation sees a block that
            // never terminates and reports PARSE001 against balanced source.
            //
            // Newline-joined, not space-joined: the block's content is emitted text
            // and a multi-line block keeps its line structure. The `=>` constructor
            // path above space-joins because a constructor's braces carry FIELDS,
            // where layout is not part of the value.
            //
            // Each line is TRIMMED before joining, which is what the statement-level
            // collectors do and what a top-level multi-line block already emits
            // (900_HELLO_WORLD dedents both of its lines). Carrying the source
            // indentation through instead would dedent the first line — it follows
            // the `{` — while keeping it on every later one.
            {
                var block_depth = lexer.countBraceDepthChange(inv_str);
                if (block_depth > 0) {
                    // The parse arena retains every intermediate string. Grow one
                    // buffer instead of copying the entire prefix for each line.
                    var block: std.ArrayList(u8) = .empty;
                    errdefer block.deinit(self.allocator);
                    try block.appendSlice(self.allocator, inv_str);
                    try self.collectBracedLines(&block, &block_depth, .source);
                    inv_str = try block.toOwnedSlice(self.allocator);
                }
            }

            // Point-free chain over multiple lines: `~head = step` followed by
            // indented `|> step` lines. Stitch those steps onto inv_str so the
            // existing inline-chain machinery (has_inline_chain →
            // parseInlineContinuation, which itself grabs base-indent handlers
            // via parseContinuations) handles the chain AND the dedented choke
            // below it. Stops at the first non-`|>` line (a `| branch` choke) or
            // a dedent to the head level.
            {
                const head_indent = lexer.getIndent(line);
                while (self.current < self.lines.len) {
                    const nl = self.lines[self.current];
                    const nt = lexer.trim(nl);
                    if (nt.len < 2 or nt[0] != '|' or nt[1] != '>') break;
                    if (lexer.getIndent(nl) <= head_indent) break;
                    inv_str = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ inv_str, nt });
                    self.current += 1;
                }
            }

            // A multi-line CALL may leave parens open on the definition line
            // (`~test = step-a(x:10): a |> step-b(` … `a,\n b:20,\n c:30\n)`):
            // join the following lines until the parens balance, so
            // parseEventInvocation sees a complete call instead of reporting
            // "unbalanced parentheses" against a call whose args span lines.
            // Same joiner the branch-continuation path uses (pinned by 210_019;
            // quote-aware so literals can't fake an open paren).
            {
                var paren_depth: i32 = netParens(inv_str);
                while (paren_depth > 0 and self.current < self.lines.len) {
                    const nt = lexer.trim(self.lines[self.current]);
                    self.current += 1;
                    inv_str = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ inv_str, nt });
                    paren_depth += netParens(nt);
                }
            }

            const invocation = try self.parseEventInvocation(inv_str);

            // If body has an inline |> chain (e.g. `head() |> tail() | branch ...`),
            // parseEventInvocation only captured the head; route the tail through
            // parseInlineContinuation so the next step isn't silently dropped.
            const has_inline_chain = findTopLevelPipeArrow(inv_str) != null;

            // Same-line `=> construct` after a bare-return head bind
            // (`~run = head(): v => ok v`): the construct has no `| branch` wrapper
            // (the `: v` bind moved onto the head via return_binding), so neither
            // the `|>` chain path nor the next-line parseContinuations sees it.
            // Detect the depth-0 `=>` and build a void-branch construct continuation.
            const same_line_arrow: ?usize = blk: {
                if (has_inline_chain) break :blk null;
                // Only the bare-return bind shape (`head(): v => construct`). A
                // same-line `head() | branch r => construct` (single-pipe, no bind,
                // e.g. 430_004/007) has NO return_binding and must keep flowing
                // through parseContinuations — never treat its `=>` as the head's.
                // The no-bind DIRECT construct (`head(): v => construct` and now
                // `head() => construct`, where `=>` follows the call with no pipe)
                // is the head's own terminal: a statement step that constructs the
                // enclosing flow's branch. Without this the `=> ok` after
                // `step = print.ln("STEP")` was silently DROPPED — the flow body
                // arrived empty, the handler fell off the end with no return
                // (220_030, found 2026-09-06). The pipe-shaped forms keep flowing
                // through parseContinuations, as before.
                if (invocation.return_binding == null) {
                    // The pipe-shaped forms (`head() | branch r => construct`)
                    // must flow through parseContinuations — never treat their
                    // `=>` as the head's. Fire only when the head call is
                    // directly followed by a depth-0 `=>` with NO `|`/`!` pipe
                    // in between (a statement step constructing the enclosing
                    // flow's branch: `step = print.ln("STEP") => ok`).
                    const head_text = lexer.trim(inv_str);
                    var pd2: i32 = 0;
                    var bd2: i32 = 0;
                    var ins2 = false;
                    var arrow_at: ?usize = null;
                    var two: usize = 0;
                    while (two < head_text.len) : (two += 1) {
                        const c = head_text[two];
                        if (c == '"' and (two == 0 or head_text[two - 1] != '\\')) {
                            ins2 = !ins2;
                            continue;
                        }
                        if (ins2) continue;
                        if (c == '(') {
                            pd2 += 1;
                            continue;
                        }
                        if (c == ')') {
                            pd2 -= 1;
                            continue;
                        }
                        if (c == '{') {
                            bd2 += 1;
                            continue;
                        }
                        if (c == '}') {
                            bd2 -= 1;
                            continue;
                        }
                        if (pd2 == 0 and bd2 == 0 and c == '|') break; // pipe → not ours
                        if (pd2 == 0 and bd2 == 0 and c == '=' and two + 1 < head_text.len and head_text[two + 1] == '>') {
                            arrow_at = two;
                            break;
                        }
                    }
                    if (arrow_at) |at| break :blk at;
                    break :blk null;
                }
                break :blk indexOfTopLevelOp(inv_str, "=", '>');
            };

            // Same-line `-> produce` after a bare-return head bind
            // (`~combo = head(): v -> v`): the produce arm, twin of the `=>`
            // construct arm above. `->` produces the bound value (or any
            // expression) as the enclosing event's bare `-> T` return, with no
            // `| branch` wrapper. Detect the depth-0 `->` and build a
            // bare-return continuation (same node the flat `~e -> expr` impl uses).
            const same_line_produce: ?usize = blk: {
                if (has_inline_chain) break :blk null;
                if (invocation.return_binding == null) break :blk null;
                break :blk indexOfTopLevelOp(inv_str, "-", '>');
            };

            const continuations = if (same_line_produce) |pidx| produce_blk: {
                const produce_str = lexer.trim(inv_str[pidx + 2 ..]);
                const conts = try self.allocator.alloc(ast.Continuation, 1);
                conts[0] = try self.bareReturnContinuation(produce_str, 0, .{ .file = "generated", .line = 0, .column = 0 }, &.{});
                break :produce_blk conts;
            } else if (same_line_arrow) |aidx| arrow_blk: {
                const construct_str = lexer.trim(inv_str[aidx + 2 ..]);
                const ctor = try self.parseConstructString(construct_str);
                const conts = try self.allocator.alloc(ast.Continuation, 1);
                conts[0] = ast.Continuation{
                    .branch = try self.allocator.dupe(u8, ""),
                    .binding = null,
                    .condition = null,
                    .node = .{ .branch_constructor = ctor },
                    .indent = 0,
                    .continuations = &.{},
                };
                break :arrow_blk conts;
            } else if (has_inline_chain)
                try self.parseInlineContinuation(inv_str, lexer.getIndent(line), head_line_idx)
            else
                try self.parseContinuations(lexer.getIndent(line));

            return self.flowItem(invocation, continuations, sub_pre_label, event_path, impl_variant, annotations, head_line_idx, lexer.getIndent(line));
        }

        // Flow body on next line(s) - handle multi-line flows
        if (self.current >= self.lines.len) {
            try self.reporter.addError(
                .PARSE003,
                self.current,
                1,
                "expected subflow body after '='",
                .{},
            );
            return error.UnexpectedEof;
        }

        // Skip blank lines
        while (self.current < self.lines.len) {
            const next_line = self.lines[self.current];
            const trimmed_next = lexer.trim(next_line);
            if (trimmed_next.len > 0) break;
            self.current += 1;
        }

        if (self.current >= self.lines.len) {
            try self.reporter.addError(
                .PARSE003,
                self.current,
                1,
                "expected subflow body after '='",
                .{},
            );
            return error.UnexpectedEof;
        }
        const body_line = self.lines[self.current];
        const trimmed_body = lexer.trim(body_line);

        // Reject Zig-style struct syntax: .{ .field = value }
        // Koru uses: branch_name { field: value }
        if (lexer.startsWith(trimmed_body, ".{")) {
            return self.fail(
                .PARSE003,
                self.current + 1,
                1,
                "Zig-style struct syntax '.{{' is not valid Koru — use 'branch_name {{ field: value }}' instead",
                .{},
            );
        }

        // Check for branch constructor (immediate return syntax)
        const brace_idx = std.mem.indexOf(u8, trimmed_body, "{");
        if (brace_idx) |b_idx| {
            const before_brace = lexer.trim(trimmed_body[0..b_idx]);
            if (std.mem.indexOf(u8, before_brace, ".") == null and
                !std.mem.containsAtLeast(u8, before_brace, 1, "(") and
                !lexer.startsWith(trimmed_body, "|"))
            { // Not a continuation
                // It's an immediate branch constructor!
                // Check if it's multiline by looking for closing brace
                const closing_idx = std.mem.lastIndexOf(u8, trimmed_body, "}");

                if (closing_idx != null and closing_idx.? > b_idx) {
                    // Single-line branch constructor
                    self.current += 1;
                    const branch_constructor = try self.parseBranchConstructorWithContext(trimmed_body);
                    return try self.immediateImplItem(event_path, branch_constructor, annotations, head_line_idx, line);
                } else {
                    // Multi-line branch constructor - collect all lines
                    var constructor_content = try std.ArrayList(u8).initCapacity(self.allocator, 256);
                    defer constructor_content.deinit(self.allocator);

                    // Add the first line
                    try constructor_content.appendSlice(self.allocator, trimmed_body);
                    try constructor_content.append(self.allocator, ' ');

                    // Track brace depth
                    var brace_depth: i32 = 1;
                    self.current += 1; // Move to next line

                    try self.collectBracedLines(&constructor_content, &brace_depth, .constructor);

                    // Parse the complete constructor
                    const branch_constructor = try self.parseBranchConstructorWithContext(constructor_content.items);
                    return try self.immediateImplItem(event_path, branch_constructor, annotations, head_line_idx, line);
                }
            }
        }

        // Check if the line is an invocation or a continuation
        if (lexer.startsWith(trimmed_body, "|")) {
            // Continuation-only subflow (no explicit invocation on first line)
            // Push in_subflow_impl context to allow full expressions in branch constructors
            try self.context_stack.append(self.allocator, .in_subflow_impl);
            defer _ = self.context_stack.pop();

            // Create a pass-through invocation duplicating the event path
            var dup_segments = try self.allocator.alloc([]const u8, event_path.segments.len);
            for (event_path.segments, 0..) |seg, i| {
                dup_segments[i] = try self.allocator.dupe(u8, seg);
            }
            const invocation = ast.Invocation{
                .path = ast.DottedPath{
                    .module_qualifier = if (event_path.module_qualifier) |mq| try self.allocator.dupe(u8, mq) else null,
                    .segments = dup_segments,
                },
                .args = &.{},
            };

            // Now parse all the continuations starting from current line
            const continuations = try self.parseContinuations(lexer.getIndent(line));

            return self.flowItem(invocation, continuations, null, event_path, impl_variant, annotations, head_line_idx, lexer.getIndent(line));
        }

        // Otherwise parse as normal flow starting with an invocation
        // Push in_subflow_impl context to allow full expressions in branch constructors
        try self.context_stack.append(self.allocator, .in_subflow_impl);
        defer _ = self.context_stack.pop();

        // A leading `#name` is a pre-invocation label anchor (see the
        // same-line body path above).
        var sub_pre_label: ?[]const u8 = null;
        var inv_str = trimmed_body;
        if (lexer.startsWith(inv_str, "#")) {
            if (std.mem.indexOfAny(u8, inv_str, " \t")) |sp| {
                const lbl = inv_str[1..sp];
                if (lbl.len > 0 and isValidIdentifier(lbl)) {
                    sub_pre_label = try self.allocator.dupe(u8, lbl);
                    inv_str = lexer.trim(inv_str[sp + 1 ..]);
                }
            }
        }

        const invocation = try self.parseEventInvocation(inv_str);

        // A `|>` chain written INLINE on the body line parses EXACTLY like its
        // same-line spelling (`~go = a(): v |> b(x: v)`) — the ONE rule for
        // `|>` chains this parser states at parseMultiLinePipeChain. This path
        // was the single place that did not apply it: `parseEventInvocation`
        // captures only the HEAD, so without the route below every tail step
        // was silently discarded and the subflow produced the head's value.
        // Nothing refused it — `go = bump(x: 3): d1 |> bump(x: d1): d2 -> d2`
        // returned 12 on one line and 6 across two (210_200 pins both).
        //
        // The corpus had exactly ONE user (110_006's helper.kz), red for 21
        // days as `KORU100 unused binding 'd1'` — true of the tree the parser
        // built, false of the program written. Line-start `|>` lines are a
        // different shape and already handled by parseContinuations below.
        const body_has_inline_chain = findTopLevelPipeArrow(inv_str) != null;

        const body_line_idx = self.current;
        self.current += 1; // Move past the invocation line
        const continuations = if (body_has_inline_chain)
            try self.parseInlineContinuation(inv_str, lexer.getIndent(body_line), body_line_idx)
        else
            try self.parseContinuations(lexer.getIndent(body_line));

        return self.flowItem(invocation, continuations, sub_pre_label, event_path, impl_variant, annotations, body_line_idx, lexer.getIndent(body_line));
    }

    fn parseImplicitFlowBlock(self: *Parser, base_indent: usize) ![]ast.Continuation {
        // Parse the flow content inside {} and then any output continuations after
        // Returns ALL continuations - the caller will package the flow part appropriately

        var all_continuations = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 8);
        errdefer {
            for (all_continuations.items) |*cont| {
                cont.deinit(self.allocator);
            }
            all_continuations.deinit(self.allocator);
        }

        // First, parse the flow content inside {}
        var flow_ast_continuations = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 4);
        defer flow_ast_continuations.deinit(self.allocator);

        var inside_braces = true;

        while (self.current < self.lines.len and inside_braces) {
            const line = self.lines[self.current];
            const trimmed = lexer.trim(line);

            // Check for closing brace
            if (std.mem.eql(u8, trimmed, "}")) {
                self.current += 1;
                inside_braces = false;
                break;
            }

            // Skip empty lines
            if (trimmed.len == 0) {
                self.current += 1;
                continue;
            }

            // Inside {}, we require ~ for each flow
            if (!lexer.startsWith(trimmed, "~")) {
                try self.reporter.addError(
                    .PARSE001,
                    self.current + 1,
                    0,
                    "Flows inside block must start with ~",
                    .{},
                );
                return error.MissingTilde;
            }

            // Parse this flow and its continuations
            const flow_invocation_str = trimmed[1..]; // Skip ~

            // Parse the invocation
            const flow_invocation = try self.parseEventInvocation(flow_invocation_str);

            // Move past the invocation line before parsing continuations
            self.current += 1;

            // Parse its continuations (must be exhaustive!)
            const indent = lexer.getIndent(line);
            const flow_continuations = try self.parseContinuations(indent);

            // Package as a single continuation representing this flow
            // We'll mark it specially so the emitter knows it's a flow item
            const flow_cont = ast.Continuation{
                .branch = try self.allocator.dupe(u8, "<flow_ast_item>"),
                .binding = null,
                .condition = null,
                .node = .{ .invocation = flow_invocation },
                .indent = indent,
                .continuations = flow_continuations,
                .location = self.getCurrentLocation(),
            };

            try flow_ast_continuations.append(self.allocator, flow_cont);
        }

        // Now parse any output continuations after the }
        // These are DIRECT continuations of the invocation (not siblings), so use normal mode
        const output_continuations = try self.parseContinuations(base_indent);

        // Combine: flow items first, then output continuations
        for (flow_ast_continuations.items) |cont| {
            try all_continuations.append(self.allocator, cont);
        }
        for (output_continuations) |cont| {
            try all_continuations.append(self.allocator, cont);
        }

        // The caller will need to distinguish flow items from output continuations
        // For now, we use the special "<flow_ast_item>" branch name as a marker

        return all_continuations.toOwnedSlice(self.allocator);
    }

    fn parseImplicitSourceBlock(self: *Parser, base_indent: usize, phantom_type: ?[]const u8, strict: bool) anyerror!struct { source: []const u8, continuations: []ast.Continuation, phantom_type: ?[]const u8, bind_name: ?[]const u8 } {
        // Parse Source content inside {} as raw text, then any output continuations after
        // Source is captured as a string - no parsing of flows inside
        //
        // INDENT-AWARE: We dedent the content by stripping the minimum indentation
        // from all non-empty lines. This allows natural code formatting:
        //
        //   ~print [text]{
        //       <h1>Hello</h1>
        //       <p>World</p>
        //   }
        //
        // Captures "<h1>Hello</h1>\n<p>World</p>\n" (no leading spaces)

        var source_lines = try std.ArrayList([]const u8).initCapacity(self.allocator, 8);
        defer source_lines.deinit(self.allocator);

        var inside_braces = true;
        var min_indent: ?usize = null;
        var first_content_indent: ?usize = null;
        var inline_close_line: ?[]const u8 = null;
        var inline_bind_name: ?[]const u8 = null;
        var inline_close_tail: ?[]const u8 = null;

        // First pass: collect lines and find minimum indentation
        while (self.current < self.lines.len and inside_braces) {
            const line = self.lines[self.current];
            const trimmed = lexer.trim(line);
            const line_indent = lexer.getIndent(line);

            // Track indent of first non-empty content line
            if (first_content_indent == null and trimmed.len > 0 and !std.mem.eql(u8, trimmed, "}")) {
                first_content_indent = line_indent;
            }

            // Check for closing brace - must be on its own line
            // Accept if: less indented than first content line (or at base_indent if no content yet)
            // This handles both top-level and nested-in-pipeline cases
            const close_threshold = first_content_indent orelse base_indent;

            // A `}` alone at or below the head's own indent is the close even
            // when no content line has arrived yet. Without this clause an
            // empty block (head `{`, then `}` at head indent) has no
            // first_content_indent, so `}` at base_indent fails
            // `line_indent < close_threshold`, gets captured AS content, and
            // the scan runs on to swallow the next declaration's `}` —
            // 210_311 (.k) / 210_312 (.kz).
            if (std.mem.eql(u8, trimmed, "}") and
                (line_indent < close_threshold or
                    (first_content_indent == null and line_indent <= base_indent))) {
                self.current += 1;
                inside_braces = false;
                break;
            }

            // Inline continuation after `}`: `} |> next()`, `}: f |> next()`,
            // `}: f -> { … }` (bare-return produce) or `}: f => …` — a
            // continuation after a source block is always inline, so the block
            // must close at the `}` even when one follows on the same line. A
            // `: name` between the `}` and the operator is the block's return
            // BIND (`fmt.blk { … }: f` — the `: name` rule), surfaced with the
            // tail so the bind survives the cut.
            if (std.mem.startsWith(u8, trimmed, "}") and !std.mem.eql(u8, trimmed, "}")) {
                var rest = lexer.trim(trimmed[1..]);
                var bind_name_slice: ?[]const u8 = null;
                if (rest.len > 0 and rest[0] == ':') {
                    const bind_rest = lexer.trim(rest[1..]);
                    var name_end: usize = 0;
                    while (name_end < bind_rest.len and
                        (std.ascii.isAlphanumeric(bind_rest[name_end]) or
                            bind_rest[name_end] == '_' or bind_rest[name_end] == '-')) : (name_end += 1)
                    {}
                    if (name_end == 0) {
                        return self.fail(.PARSE001, self.current + 1, 0, "expected a binding name after the colon on the source-block close line (close-brace colon name then a chain or produce operator)", .{});
                    }
                    bind_name_slice = bind_rest[0..name_end];
                    rest = lexer.trim(bind_rest[name_end..]);
                }
                var op_len: usize = 0;
                var op_keep = false;
                inline for (.{ "|>", "->", "=>" }) |op| {
                    if (std.mem.startsWith(u8, rest, op)) {
                        op_len = op.len;
                        // `|>` is a chain marker — the tail is what FOLLOWS it.
                        // `->` / `=>` are produce/construct operators — the tail
                        // IS the operator plus its expression.
                        op_keep = !std.mem.eql(u8, op, "|>");
                        break;
                    }
                }
                if (op_len > 0 or bind_name_slice != null) {
                    if (bind_name_slice) |bs| {
                        inline_bind_name = try self.allocator.dupe(u8, bs);
                    }
                    if (op_len > 0) {
                        inline_close_tail = if (op_keep) rest else lexer.trim(rest[op_len..]);
                    }
                    inline_close_line = line;
                    self.current += 1;
                    inside_braces = false;
                    break;
                }
            }

            // Track minimum indentation of non-empty lines
            if (trimmed.len > 0) {
                if (min_indent == null or line_indent < min_indent.?) {
                    min_indent = line_indent;
                }
            }

            try source_lines.append(self.allocator, line);
            self.current += 1;
        }

        const dedent = min_indent orelse 0;

        // Calculate total length after dedenting
        const total_len = blk: {
            var len: usize = 0;
            for (source_lines.items) |line| {
                // Dedent: skip first 'dedent' characters if line is long enough
                const dedented_len = if (line.len >= dedent) line.len - dedent else line.len;
                len += dedented_len + 1; // +1 for newline
            }
            break :blk len;
        };

        var source_buf = try self.allocator.alloc(u8, total_len);
        var pos: usize = 0;
        for (source_lines.items) |line| {
            // Dedent: skip first 'dedent' characters
            const dedented = if (line.len >= dedent) line[dedent..] else line;
            @memcpy(source_buf[pos..][0..dedented.len], dedented);
            pos += dedented.len;
            source_buf[pos] = '\n';
            pos += 1;
        }

        // ONE trailing-edge convention for stored Source text: trimmed. The
        // continuation-position path (parseEventInvocation) has always
        // trimmed; this root-position path kept a trailing newline, so the
        // same block spelled at different positions stored different bytes
        // (canon signal from the printer round-trip harness, 2026-07-02).
        // The trailing newline is layout, not content — consumers that emit
        // newlines normalize themselves (320_093: both conventions printed
        // identical output). Dupe rather than sub-slice: callers free the
        // returned text by its own ptr/len.
        const trimmed_source = std.mem.trimRight(u8, source_buf[0..pos], " \t\r\n");
        const source = try self.allocator.dupe(u8, trimmed_source);
        self.allocator.free(source_buf);

        // Now parse any output continuations after the }
        // In strict mode (pipeline context), only collect continuations MORE indented than base_indent
        // This prevents sibling branches at the pipeline level from being consumed as children
        var output_continuations: []ast.Continuation = undefined;
        const bind_name = inline_bind_name;
        if (inline_close_tail) |tail| {
            const close_line_idx = if (self.current > 0) self.current - 1 else self.current;
            const tail_location = self.getLineLocation(close_line_idx, 0);

            // A `->` / `=>` close tail is a bare-return PRODUCE, the same node
            // the branch path builds when it strips a top-level arrow: a single
            // continuation carrying the produce expression (`}: f -> { body: f }`).
            // parsePipelineContinuationBase refuses a leading arrow — route it
            // here instead.
            const tail_lit = lexer.trim(tail);
            if (tail_lit.len >= 2 and (std.mem.startsWith(u8, tail_lit, "->") or std.mem.startsWith(u8, tail_lit, "=>"))) {
                const expr = lexer.trim(tail_lit[2..]);
                const produce_cont = try self.bareReturnContinuation(expr, base_indent, tail_location, &.{});
                var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                try cont_list.append(self.allocator, produce_cont);
                output_continuations = try cont_list.toOwnedSlice(self.allocator);
            } else {
                // Mirror parsePipelineContinuationBase's Source-block pipeline step without
                // mutual recursion (that path also calls parseImplicitSourceBlock).
                const has_open_brace = std.mem.indexOf(u8, tail, "{") != null;
                const has_close_brace = std.mem.indexOf(u8, tail, "}") != null;
                if (has_open_brace and !has_close_brace) {
                    const brace_idx = std.mem.lastIndexOf(u8, tail, "{") orelse unreachable;
                    const invocation_str = lexer.trim(tail[0..brace_idx]);
                    const temp_invocation = try self.parseEventInvocation(invocation_str);
                    const path_str = try self.pathToString(temp_invocation.path);
                    defer self.allocator.free(path_str);

                    var has_source_param = false;
                    var unresolved = false;
                    if (self.registry.getEventType(path_str)) |event_type| {
                        if (event_type.input_shape) |shape| {
                            for (shape.fields) |field| {
                                if (field.is_source) {
                                    has_source_param = true;
                                    break;
                                }
                            }
                        }
                    } else {
                        unresolved = true;
                    }

                    if (has_source_param or unresolved) {
                        const tail_source = try self.parseImplicitSourceBlock(base_indent, null, true);
                        var final_invocation: ast.Invocation = undefined;
                        if (self.registry.getEventType(path_str)) |event_type| {
                            final_invocation = try self.createImplicitSourceInvocation(
                                temp_invocation,
                                tail_source.source,
                                tail_source.phantom_type,
                                event_type,
                            );
                        } else {
                            final_invocation = try self.createImplicitSourceInvocationDefault(
                                temp_invocation,
                                tail_source.source,
                                tail_source.phantom_type,
                            );
                        }
                        // `: name` close bind, same rule as the root path.
                        if (tail_source.bind_name) |bnn| {
                            final_invocation.return_binding = bnn;
                        }
                        self.allocator.free(tail_source.source);

                        const step = ast.Step{ .invocation = final_invocation };
                        const tail_cont = ast.Continuation{
                            .branch = try self.allocator.dupe(u8, ""),
                            .binding = null,
                            .condition = null,
                            .condition_expr = null,
                            .node = step,
                            .indent = base_indent,
                            .continuations = tail_source.continuations,
                            .location = tail_location,
                        };
                        var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                        try cont_list.append(self.allocator, tail_cont);
                        output_continuations = try cont_list.toOwnedSlice(self.allocator);
                    } else {
                        const tail_cont = try self.parsePipelineContinuationBase(tail, base_indent, tail_location, &.{});
                        var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                        try cont_list.append(self.allocator, tail_cont);
                        output_continuations = try cont_list.toOwnedSlice(self.allocator);
                    }
                } else {
                    const tail_cont = try self.parsePipelineContinuationBase(tail, base_indent, tail_location, &.{});
                    var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                    try cont_list.append(self.allocator, tail_cont);
                    output_continuations = try cont_list.toOwnedSlice(self.allocator);
                }
            }
        } else if (strict) {
            output_continuations = try self.parseContinuationsWithMode(base_indent, true);
        } else {
            output_continuations = try self.parseContinuations(base_indent);
        }

        return .{
            .source = source,
            .continuations = output_continuations,
            .phantom_type = phantom_type,
            .bind_name = bind_name,
        };
    }

    /// Parse inline continuation (same-line |> pattern)
    /// Used for void event chaining: ~void_event() |> another_event()
    fn parseInlineContinuation(self: *Parser, full_line: []const u8, indent: usize, line_idx: usize) ![]ast.Continuation {
        // Find the first |> that's not inside parentheses
        var pipe_idx: ?usize = null;
        var paren_depth: i32 = 0;
        var i: usize = 0;
        while (i < full_line.len - 1) : (i += 1) {
            const c = full_line[i];
            if (c == '(') paren_depth += 1;
            if (c == ')') paren_depth -= 1;
            if (c == '|' and full_line[i + 1] == '>' and paren_depth == 0) {
                pipe_idx = i;
                break;
            }
        }

        if (pipe_idx == null) {
            // No inline continuation found
            return &[_]ast.Continuation{};
        }

        // The chain's own source line, from the index the caller read it at —
        // NOT the cursor, which parseContinuations below walks past the
        // following handler lines. Every step of an inline chain lives on this
        // line, and a diagnostic that names a step (KORU100, KORU106) must
        // point at it, not at wherever the cursor happened to stop.
        const chain_location = self.getLineLocation(line_idx, indent);

        // Extract the continuation part after |>
        var continuation_part = lexer.trim(full_line[pipe_idx.? + 2 ..]);

        // A `|>` with nothing after it is a dangling operator — the same
        // refusal branch position applies (`| ok x |>`, 210_066). Without it
        // the operator is silently swallowed, the next line becomes an
        // unrelated flow, and the fault resurfaces one checker later as
        // KORU100 on a binding the author did use (210_238).
        if (continuation_part.len == 0 or
            lexer.trim(try lexer.stripLineComments(self.allocator, continuation_part)).len == 0)
        {
            try self.reporter.addErrorWithHintAndSpan(
                .PARSE001,
                chain_location.line,
                chain_location.column,
                2,
                "Step must follow '|>' on the same line",
                .{},
                "Put the step inline after `|>`, or lead the next line with `|>` — a trailing `|>` does not continue the chain.",
                .{},
            );
            return error.ParseError;
        }

        // A trailing top-level `-> produce` on the LAST step of the chain
        // (`... |> tail(args): v -> expr`) is the produce arm at the end of a
        // chained subflow body (the metacircular `frontend` pipeline shape).
        // `->` is not a chain delimiter (only `|>`/`=>` split), so it rides on
        // the final segment; strip it here and attach a bare-return
        // continuation to the innermost step below — the same node the
        // non-chained `head(): v -> expr` produce uses.
        var produce_tail: ?[]const u8 = null;
        if (indexOfTopLevelArrow(continuation_part)) |aidx| {
            produce_tail = lexer.trim(continuation_part[aidx + 2 ..]);
            continuation_part = lexer.trim(continuation_part[0..aidx]);
        }

        // Parse the pipeline steps from the continuation
        // Inline `~A() |> ...` is a void chain, not a branch handler body.
        //
        // `chain_location`, NOT `getCurrentLocation()`. The head line is already
        // consumed by the time we get here, so the cursor names the line AFTER
        // the chain — and with every stage on one physical line, every step
        // inherited it. A diagnostic on a mid-chain call then pointed at the
        // first branch arm below, i.e. at working code (210_201's second
        // witness). The two continuations built further down already use
        // `chain_location`; only the steps were reading the cursor.
        const steps = try self.parsePipelineSteps(continuation_part, false, chain_location);

        if (steps.len == 0) {
            return &[_]ast.Continuation{};
        }

        // Build chain of continuations from back to front
        // Each step becomes a continuation with empty branch, pointing to the next step
        // Last step gets the nested multi-line continuations

        // parseContinuations (not parseNestedContinuationsForLevel) so same-indent
        // branches under `~A() |> B()` attach to B, matching standalone-head shape.
        const nested_continuations = try self.parseContinuations(indent);

        // Start with the last step's continuations. If the chain ends in a
        // `-> produce` arm, that bare-return continuation is the innermost
        // (attached to the final step); otherwise the multi-line nested
        // continuations are.
        //
        // A produce is a TERMINUS — nothing continues it — so the multi-line
        // handler lines that follow (`! warn m |> …`, the last step's effect
        // arms) are its SIBLINGS on that step, not its children. Nesting them
        // under the produce hid them from the step's effect wiring, so the
        // handler was silently dropped and the produce was emitted as a
        // value-producing step instead of a return (210_189).
        var current_continuations: []ast.Continuation = if (produce_tail) |pt| blk: {
            const conts = try self.allocator.alloc(ast.Continuation, 1 + nested_continuations.len);
            conts[0] = try self.bareReturnContinuation(pt, indent, chain_location, &.{});
            @memcpy(conts[1..], nested_continuations);
            self.allocator.free(nested_continuations);
            break :blk conts;
        } else nested_continuations;

        // Work backwards through steps, building the chain
        var step_idx: usize = steps.len;
        while (step_idx > 0) {
            step_idx -= 1;

            const step = steps[step_idx];

            // Create continuation for this step
            var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
            try cont_list.append(self.allocator, ast.Continuation{
                .branch = try self.allocator.dupe(u8, ""), // Empty branch for void event continuation
                .binding = null,
                .binding_type = .branch_payload,
                .condition = null,
                .condition_expr = null,
                .node = step,
                .indent = indent,
                .continuations = current_continuations,
                .location = chain_location,
            });

            current_continuations = try cont_list.toOwnedSlice(self.allocator);
        }

        return current_continuations;
    }

    fn parseContinuations(self: *Parser, base_indent: usize) ![]ast.Continuation {
        return self.parseContinuationsWithMode(base_indent, false);
    }

    /// What a comment-only line inside a flow chain turns out to be, decided
    /// by the next meaningful line after it (peeked past further comments and
    /// blanks).
    const ChainComment = enum {
        /// A `|`/`!` handler arm follows — the comment splits the dispatch
        /// block from its head (or sibling arms from each other). KORU010 is
        /// emitted; the caller returns error.ParseError. (510_080)
        refused,
        /// A `|>` chain step follows — narration between steps is trivia and
        /// the chain survives. The caller consumes the comment line and keeps
        /// scanning. (210_239)
        trivia,
        /// No continuation follows — the chain ended before the comment.
        end,
    };

    /// Caller is on a comment-only line while scanning a flow chain. Peek
    /// ahead past further comments and blanks: a `|`/`!` handler arm after
    /// the comment means the comment splits the flow from its dispatch —
    /// emit KORU010 and report .refused. A `|>` step after the comment is
    /// just narration between steps — .trivia. Anything else means the chain
    /// already ended — .end.
    fn chainCommentDisposition(self: *Parser) !ChainComment {
        var peek = self.current + 1;
        while (peek < self.lines.len) {
            const next = self.lines[peek];
            const trimmed = lexer.trim(next);
            if (trimmed.len == 0) return .end;
            if (lexer.isCommentLine(next)) {
                peek += 1;
                continue;
            }
            if (lexer.isContinuationLine(next)) {
                // `|>` sequences steps — a comment between them changes
                // nothing about which steps are chained. `| name`/`! name`
                // are the dispatch block; a comment there still refuses.
                if (trimmed[0] == '|' and trimmed.len >= 2 and trimmed[1] == '>') {
                    return .trivia;
                }
                const indent = lexer.getIndent(self.lines[self.current]);
                try self.reporter.addErrorWithHint(
                    .KORU010,
                    self.current + 1,
                    indent + 1,
                    "comment line inside a flow chain",
                    .{},
                    "comments cannot split a flow from its branch handlers. Move the comment above the whole flow, or trail it after a complete line: '| ok |> done()  // note'.",
                    .{},
                );
                return .refused;
            }
            return .end;
        }
        return .end;
    }

    /// Parse continuations with optional strict indentation mode.
    /// When require_more_indented is true, only collect continuations that are
    /// MORE indented than base_indent (indent > base_indent). This is used after
    /// Source blocks where sibling continuations should NOT be collected.
    fn parseContinuationsWithMode(self: *Parser, base_indent: usize, require_more_indented: bool) ![]ast.Continuation {
        var continuations = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 8);
        errdefer {
            for (continuations.items) |*cont| {
                cont.deinit(self.allocator);
            }
            continuations.deinit(self.allocator);
        }

        // Determine expected indent for direct children
        // If this is following a ~flow line at indent 0, children are at indent 0 or greater
        // If there's leading space, look for the first continuation to set the level
        var expected_indent: ?usize = null;

        // Ordering rule (KORU023): effect `!` handlers precede terminal `|` handlers
        // at the dispatch site, mirroring the decl-side rule.
        var seen_terminal_handler: bool = false;

        while (self.current < self.lines.len) {
            const line = self.lines[self.current];

            if (lexer.isCommentLine(line)) {
                switch (try self.chainCommentDisposition()) {
                    .refused => return error.ParseError,
                    .trivia => {
                        self.current += 1;
                        continue;
                    },
                    .end => break,
                }
            }

            // Check if this is a continuation
            if (!lexer.isContinuationLine(line)) break;

            const indent = lexer.getIndent(line);

            // In strict mode (after Source block), only collect continuations MORE indented than base
            // This ensures sibling continuations at the same level are NOT collected
            if (require_more_indented and indent <= base_indent) break;

            // Set expected indent from first continuation if not set
            if (expected_indent == null) {
                expected_indent = indent;
            }

            // Only take continuations at the expected level
            if (indent != expected_indent.?) break;

            // Parse the continuation (which will also parse its nested continuations)
            const location = self.getLineLocation(self.current, indent);
            const handler_line = self.current + 1;
            self.current += 1; // Move past current line before parsing
            const cont = try self.parseContinuationWithNested(indent, location);

            // An unnamed `|>` step at this level, written after the previous
            // sibling step's `|`/`!` arms, is that step's JOIN — it nests
            // under the armed step (an anonymous sibling of the arms), the
            // same shape attachToDeepestChainTail produces inside arm bodies.
            // Without this the step and the join land as two anonymous
            // siblings and SHAPE002 fires for every tor, keyword or not.
            if (isChainStep(&cont) and continuations.items.len > 0 and
                isChainStep(&continuations.items[continuations.items.len - 1]))
            {
                var tail = &continuations.items[continuations.items.len - 1];
                while (tail.continuations.len > 0 and isChainStep(&tail.continuations[0])) {
                    tail = @constCast(&tail.continuations[0]);
                }
                var tail_has_arms = false;
                for (tail.continuations) |*tc| {
                    if (tc.is_catchall or tc.branch.len != 0) {
                        tail_has_arms = true;
                        break;
                    }
                }
                if (tail_has_arms) {
                    const kids = try self.allocator.alloc(ast.Continuation, tail.continuations.len + 1);
                    @memcpy(kids[0..tail.continuations.len], tail.continuations);
                    kids[tail.continuations.len] = cont;
                    if (tail.continuations.len > 0) self.allocator.free(tail.continuations);
                    tail.continuations = kids;
                    continue;
                }
            }

            // Ordering rule check. Residual (`!*` / `|*`) handlers are exempt
            // — they're symmetric ends for both sides.
            //
            // A `|>` CHAIN STEP is not a terminal handler. It shares the leading
            // `|` and parses as `.terminal`, but it names no branch — and a
            // flat multi-line chain puts its steps on continuation lines, so
            // counting them here made every arm below the first `|>` look like
            // it came after a terminal. An effect arm then tripped the rule
            // while sitting first in source order, and the hint told the author
            // to move it above handlers it was already above (210_193).
            //
            // The discriminator is the one `reattachArmsToLastStep` already
            // uses: an unnamed step is a step, a named branch is an arm
            // (ast_transform.zig isUnnamedStep).
            if (!cont.is_catchall and cont.branch.len > 0) {
                if (cont.kind == .effect and seen_terminal_handler) {
                    try errors.terminalBeforeEffect(&self.reporter, handler_line, indent + 1, cont.branch, .dispatch);
                }
                if (cont.kind == .terminal) seen_terminal_handler = true;
            }

            try continuations.append(self.allocator, cont);
        }

        return continuations.toOwnedSlice(self.allocator);
    }

    /// The flattened text of a `|>` chain plus the provenance the inline
    /// spelling throws away: which source line each chain LINK was written on.
    /// `link_lines[i]` is the 0-based index into `self.lines` of the i-th
    /// top-level `|>`/`=>` delimiter's line — the line the step it introduces
    /// stands on. Links on the head line map to the head's index; each
    /// absorbed line contributes one entry per delimiter it carries.
    const StitchedChain = struct {
        text: []const u8,
        link_lines: []const usize,
    };

    /// Join following line-start `|>` continuation lines onto `head_text`, so a
    /// multi-line pipe chain parses EXACTLY like its inline spelling — the same
    /// stitch the `=` subflow body applies (see parse of `~head = step` +
    /// indented `|> step` lines). ONE rule for `|>` chains everywhere:
    ///   - a branch head (`| ok v |> a()` / `! v x |> a()`) absorbs following
    ///     `|>` lines MORE indented than itself (equal-indent run or staircase —
    ///     both are the same chain);
    ///   - a line-start `|>` step absorbs following `|>` lines at its own
    ///     indent or deeper (consecutive `|>` lines are one chain).
    /// Comments, blanks, `| branch` handler lines, and dedents end the chain.
    /// The stitched text flows into the existing inline-chain machinery, which
    /// builds the canonical nested pyramid — so every checker downstream sees
    /// one shape regardless of how the chain was laid out in source.
    ///
    /// The join flattens away line boundaries, and every continuation the
    /// downstream wrap functions build used to inherit the head's location —
    /// a `|>` step absorbed from line 28 reported the head's line. The
    /// returned `link_lines` is the provenance that lets each wrapped step
    /// stamp the line its own `|>` stood on.
    fn stitchPipeChainLines(self: *Parser, head_text: []const u8, head_indent: usize) !StitchedChain {
        const head_is_pipe_step = head_text.len > 1 and head_text[0] == '|' and head_text[1] == '>';
        var text = head_text;
        var link_lines = try std.ArrayList(usize).initCapacity(self.allocator, 4);
        // The head line's own links: both callers consumed the head line, so
        // its index is self.current - 1. A line-start `|>` counts its leading
        // delimiter; a branch head counts each `|>`/`=>` after the binding —
        // countChainDelimiters matches what parsePipelineSteps will split.
        const head_line_idx = self.current - 1;
        for (0..countChainDelimiters(head_text)) |_| {
            try link_lines.append(self.allocator, head_line_idx);
        }
        while (self.current < self.lines.len) {
            var idx = self.current;
            if (lexer.isCommentLine(self.lines[idx])) {
                // Comments are trivia between `|>` links — the same ruling
                // chainCommentDisposition applies below ("a comment between
                // them changes nothing about which steps are chained"). Peek
                // to the next meaningful line; a blank still ends the chain,
                // and if what follows isn't a `|>` the comments stay for the
                // continuation loop's own disposition (arm → KORU010).
                var peek = idx + 1;
                while (peek < self.lines.len and lexer.isCommentLine(self.lines[peek])) peek += 1;
                if (peek >= self.lines.len or lexer.trim(self.lines[peek]).len == 0) break;
                idx = peek;
            }
            const nl = self.lines[idx];
            const nt = lexer.trim(nl);
            if (nt.len < 2 or nt[0] != '|' or nt[1] != '>') break;
            const ni = lexer.getIndent(nl);
            if (head_is_pipe_step) {
                if (ni < head_indent) break;
            } else {
                if (ni <= head_indent) break;
            }
            // Trailing `//` line-comments must not swallow the joined steps:
            // strip them from each segment before joining (a `//` inside a
            // string literal is data and stays). Reuses the file-level
            // stripTrailingLineComment helper.
            for (0..countChainDelimiters(nt)) |_| {
                try link_lines.append(self.allocator, idx);
            }
            text = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{
                stripTrailingLineComment(text),
                stripTrailingLineComment(nt),
            });
            self.current = idx + 1;
        }
        return .{
            .text = text,
            .link_lines = try link_lines.toOwnedSlice(self.allocator),
        };
    }

    /// The stored location of the `|>`-chain link at `link_idx`: the source
    /// line the link's delimiter stood on, keeping the head stamp's file and
    /// column. `link_lines` is empty for chains that never crossed a line —
    /// and for tails handed in by callers that never stitched — and a `|>`
    /// swept up by the brace/paren collectors past the recorded links has no
    /// provenance either; the head stamp is the truest coordinate left in
    /// both cases (it is also what the old shared stamp produced).
    fn chainLinkLocation(self: *Parser, base: errors.SourceLocation, link_lines: []const usize, link_idx: usize) errors.SourceLocation {
        if (link_idx >= link_lines.len) return base;
        // base.column is already a stored 1-based column — it is the head
        // stamp's column this function is documented to keep, not an indent
        // to re-derive through getLineLocation.
        const line_idx = link_lines[link_idx];
        return .{
            .file = base.file,
            .line = if (line_idx < self.lines.len) line_idx + 1 else self.lines.len,
            .column = base.column,
        };
    }

    /// A `-> produce` arm: bare-return branch_constructor continuation
    /// carrying `plain_value` as the tor's payload expression.
    fn bareReturnContinuation(
        self: *Parser,
        plain_value: []const u8,
        indent: usize,
        location: errors.SourceLocation,
        nested: []const ast.Continuation,
    ) !ast.Continuation {
        return .{
            .branch = try self.allocator.dupe(u8, ""),
            .binding = null,
            .condition = null,
            .node = .{ .branch_constructor = .{
                .branch_name = try self.allocator.dupe(u8, ""),
                .fields = &.{},
                .plain_value = try self.allocator.dupe(u8, plain_value),
                .has_expressions = true,
                .is_bare_return = true,
            } },
            .indent = indent,
            .continuations = nested,
            .location = location,
        };
    }

    /// Chain `steps[1..]` back-to-front as nested void continuations over
    /// `base` — each link is a singleton empty-branch continuation whose
    /// result is dropped (the void chain passes the head's result through).
    /// `link_lines`/`location` give each link its own `|>` line stamp.
    fn chainTrailingSteps(
        self: *Parser,
        steps: []const ast.Step,
        base: []const ast.Continuation,
        indent: usize,
        location: errors.SourceLocation,
        link_lines: []const usize,
    ) ![]const ast.Continuation {
        var current_nested = base;
        var step_idx: usize = steps.len;
        while (step_idx > 1) { // Skip steps[0], it's the head node
            step_idx -= 1;

            var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
            try cont_list.append(self.allocator, ast.Continuation{
                .branch = try self.allocator.dupe(u8, ""), // Empty branch for void chain step
                .binding = null,
                .binding_annotations = &[_][]const u8{},
                .binding_type = .branch_payload,
                .condition = null,
                .condition_expr = null,
                .node = steps[step_idx],
                .indent = indent,
                .continuations = current_nested,
                .location = self.chainLinkLocation(location, link_lines, step_idx),
            });

            current_nested = try cont_list.toOwnedSlice(self.allocator);
        }
        return current_nested;
    }

    /// Parse the head of a `|`/`!` continuation line: stitch chained `|>`
    /// lines, detect the branch kind, and dispatch on the first glyph —
    /// `>` routes to the pipeline-step parser (a FINISHED continuation the
    /// caller returns as-is; the branch post-processing would clobber its
    /// chained-step continuations), `*` refuses the retired deref form,
    /// anything else parses a branch base for the caller to finish.
    const ContinuationHead = struct {
        cont: ast.Continuation,
        branch_kind: ast.BranchKind,
        pipeline_step: bool = false,
    };

    fn parseContinuationHead(self: *Parser, indent: usize, location: errors.SourceLocation) !ContinuationHead {
        const line = self.lines[self.current - 1]; // We already incremented
        const stitched = try self.stitchPipeChainLines(lexer.trim(line), indent);
        // link_lines is provenance for the wrap functions only — every stamp
        // is copied out as a value before this scope ends. (stitched.text is
        // NOT freed here: parsed step fields may still alias it, the same
        // lifetime rule the pre-provenance code relied on.)
        defer self.allocator.free(stitched.link_lines);
        const trimmed = stitched.text;

        // Detect kind from prefix: `|` = terminal, `!` = effect.
        const branch_kind: ast.BranchKind = if (trimmed.len > 0 and trimmed[0] == '!') .effect else .terminal;
        // Skip the | or ! prefix
        const after_bar = lexer.trim(trimmed[1..]);

        if (lexer.startsWith(after_bar, ">")) {
            // Line-start `|>` continues the preceding flow as a pipeline step
            // (point-free chain). Route to the pipeline-continuation parser —
            // its own step validation still rejects `|> _` and bare-value junk
            // (KORU103).
            const step_content = lexer.trim(after_bar[1..]);
            var pcont = try self.parsePipelineContinuationBase(step_content, indent, location, stitched.link_lines);
            pcont.kind = branch_kind;
            return .{ .cont = pcont, .branch_kind = branch_kind, .pipeline_step = true };
        }
        if (lexer.startsWith(after_bar, "*")) {
            // Glued `|*` is the residual arm — handled by the branch parser.
            // Spaced `| *…` is the retired deref continuation (`| *binding>`,
            // repudiated 2026-07-15, frag-deferred-deref-repudiated): an event
            // cannot travel as a runtime pointer. The residual arm hugs the
            // pipe — `|*` never `| *` — so the spaced form stays dead.
            if (trimmed.len < 2 or trimmed[1] != '*') {
                return self.fail(
                    .PARSE003,
                    location.line,
                    1,
                    "`| *` is not an arm spelling — the deref continuation `| *<binding>` is retired, and the residual arm is glued `|*`.",
                    .{},
                );
            }
        }
        return .{
            .cont = try self.parseBranchContinuationBase(after_bar, indent, location, stitched.link_lines),
            .branch_kind = branch_kind,
        };
    }

    fn parseContinuationInternal(self: *Parser, indent: usize, parent_indent: usize, location: errors.SourceLocation) !ast.Continuation {
        _ = parent_indent;
        const head = try self.parseContinuationHead(indent, location);
        if (head.pipeline_step) return head.cont;

        var cont = head.cont;
        // Initialize continuations as empty, will be filled by caller if needed
        cont.continuations = &[_]ast.Continuation{};
        cont.kind = head.branch_kind;

        return cont;
    }

    fn parseContinuationWithNested(self: *Parser, indent: usize, location: errors.SourceLocation) anyerror!ast.Continuation {
        const head = try self.parseContinuationHead(indent, location);

        var cont = head.cont;
        // Parse nested continuations - ONLY greater indentation means nesting
        // Same-indent continuations are siblings, period. No magic auto-nesting.
        // Pipeline steps collect too: `|> if (c)` followed by a deeper `| then`
        // arm nests the arm under the step — the flat-sibling fallback steals
        // it for an earlier step and leaves this one unhandled.
        const multi_line_continuations = try self.parseNestedContinuationsForLevel(indent);

        // FIX: If we have inline chained continuations, attach multi-line ones to the deepest
        try attachToDeepestChainTail(self.allocator, &cont, multi_line_continuations);

        cont.kind = head.branch_kind;
        return cont;
    }

    fn parseNestedContinuationsForLevel(self: *Parser, parent_indent: usize) anyerror![]ast.Continuation {
        var continuations = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 8);
        errdefer {
            for (continuations.items) |*cont| {
                cont.deinit(self.allocator);
            }
            continuations.deinit(self.allocator);
        }

        // Look for continuation lines at greater indentation
        while (self.current < self.lines.len) {
            const line = self.lines[self.current];

            if (lexer.isCommentLine(line)) {
                switch (try self.chainCommentDisposition()) {
                    .refused => return error.ParseError,
                    .trivia => {
                        self.current += 1;
                        continue;
                    },
                    .end => break,
                }
            }

            if (!lexer.isContinuationLine(line)) break;

            const indent = lexer.getIndent(line);
            if (indent <= parent_indent) break;

            // Found a nested continuation - parse it and its nested ones recursively
            const location = self.getLineLocation(self.current, indent);
            self.current += 1;
            const cont = try self.parseContinuationWithNested(indent, location);

            // After parsing this continuation, check for its nested ones

            try continuations.append(self.allocator, cont);
        }

        return continuations.toOwnedSlice(self.allocator);
    }

    fn parseContinuation(self: *Parser, indent: usize, location: errors.SourceLocation) !ast.Continuation {
        const line = self.lines[self.current];
        const trimmed = lexer.trim(line);


        // Skip the | prefix
        const after_bar = lexer.trim(trimmed[1..]);

        if (lexer.startsWith(after_bar, ">")) {
            // Pipeline continuation |>
            return self.parsePipelineContinuation(after_bar[1..], indent, location);
        } else {
            // Branch continuation
            return self.parseBranchContinuation(after_bar, indent, location);
        }
    }

    fn parsePipelineContinuation(self: *Parser, content: []const u8, indent: usize, location: errors.SourceLocation) !ast.Continuation {
        var cont = try self.parsePipelineContinuationBase(content, indent, location, &.{});

        const multi_line_continuations = try self.parseNestedContinuationsForLevel(indent);

        // If we have inline chained continuations, attach multi-line ones to the deepest
        try attachToDeepestChainTail(self.allocator, &cont, multi_line_continuations);

        return cont;
    }

    /// Parse the comma-separated field list of a shape-destructure binding
    /// (inner text, outer braces already stripped). Grammar per field —
    /// ruled 2026-10-24, name-matched, never positional:
    ///   path              — bind last(path) from payload.path (`{ pos.x }`
    ///                       binds `x`; `{ k }` is the auto-pun `{ k: k }`)
    ///   local: path       — rename: bind `local` from payload.path. Legal
    ///                       only when `local` differs from path's last
    ///                       segment — if you can pun, you must (`{ x: pos.x }`
    ///                       is refused: write `{ pos.x }`)
    ///   [ann]entry        — prefix annotations ride either form (`{ [row]f }`)
    ///   _                 — discard
    /// In `schema` mode the braces are a FIELD LIST, not a projection —
    /// reached only via a named group `my:{ ... }` (the name binds the
    /// whole payload; the shape is a codegen-inspectable definition):
    ///   ident             — declared+bound field
    ///   ident: TYPE       — typed field (`{ name: string, addr: { city } }`)
    /// Splitting happens at brace-depth 0 so nested shapes stay intact.
    fn parseDestructureFields(self: *Parser, inner: []const u8, indent: usize, schema: bool) anyerror![]const ast.DestructureField {
        var fields = try std.ArrayList(ast.DestructureField).initCapacity(self.allocator, 4);
        errdefer {
            for (fields.items) |*f| f.deinit(self.allocator);
            fields.deinit(self.allocator);
        }

        var depth: i32 = 0;
        var brk: i32 = 0;
        var start: usize = 0;
        var idx: usize = 0;
        while (idx <= inner.len) : (idx += 1) {
            const at_end = idx == inner.len;
            const split = at_end or (inner[idx] == ',' and depth == 0 and brk == 0);
            if (!at_end) {
                if (inner[idx] == '{') depth += 1;
                if (inner[idx] == '}') depth -= 1;
                // Bracket depth keeps a comma INSIDE an annotation from
                // splitting the entry — `[a(x, y)]n` is one field.
                if (inner[idx] == '[') brk += 1;
                if (inner[idx] == ']') brk -= 1;
            }
            if (!split) continue;

            const item = lexer.trim(inner[start..idx]);
            start = idx + 1;
            if (item.len == 0) continue;

            // PREFIX annotations, the language's normal form: `{ [row]e }`.
            // A destructure entry is a REQUEST and the annotation names what
            // the producer should synthesize for it. Peeled here so every
            // consumer sees a plain name plus a list; whether a given
            // annotation MEANS anything is the consumer's call, and one it
            // must refuse rather than ignore.
            var anns = try std.ArrayList([]const u8).initCapacity(self.allocator, 1);
            errdefer {
                for (anns.items) |a| self.allocator.free(a);
                anns.deinit(self.allocator);
            }
            var rest = item;
            while (rest.len > 0 and rest[0] == '[') {
                const close = std.mem.indexOfScalar(u8, rest, ']') orelse {
                    try self.reporter.addError(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "Unterminated annotation on destructure field '{s}' - expected ']'.",
                        .{item},
                    );
                    return error.InvalidBinding;
                };
                const ann = lexer.trim(rest[1..close]);
                if (ann.len > 0) {
                    try self.refuseCompilerMark(ann, self.current, indent + 2);
                    try anns.append(self.allocator, try self.allocator.dupe(u8, ann));
                }
                rest = lexer.trim(rest[close + 1 ..]);
            }

            if (schema) {
                // Field-list entry: `ident`, `ident: TYPE`, or
                // `ident: { nested }` — the old destructure grammar lives
                // verbatim inside a named group.
                var sname: []const u8 = rest;
                var stype: ?[]const u8 = null;
                var ssub: []const ast.DestructureField = &.{};
                if (std.mem.indexOfScalar(u8, rest, ':')) |colon| {
                    sname = lexer.trim(rest[0..colon]);
                    const after = lexer.trim(rest[colon + 1 ..]);
                    if (after.len >= 2 and after[0] == '{' and after[after.len - 1] == '}') {
                        ssub = try self.parseDestructureFields(lexer.trim(after[1 .. after.len - 1]), indent, true);
                    } else if (after.len > 0) {
                        stype = try self.allocator.dupe(u8, after);
                    }
                }
                if (!std.mem.eql(u8, sname, "_") and !isValidIdentifier(sname)) {
                    try self.reporter.addError(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "Invalid field name '{s}' in a named destructure group — write '{{ name, name: Type }}'.",
                        .{sname},
                    );
                    return error.InvalidBinding;
                }
                try fields.append(self.allocator, .{
                    .name = try self.allocator.dupe(u8, sname),
                    .path = try self.allocator.dupe(u8, sname),
                    .type_text = stype,
                    .sub = ssub,
                    .annotations = try anns.toOwnedSlice(self.allocator),
                });
                continue;
            }

            var name: []const u8 = undefined;
            var path: []const u8 = rest;
            var type_text: ?[]const u8 = null;

            if (std.mem.indexOfScalar(u8, rest, ':')) |colon| {
                // Rename: `{ local: path }` — the RHS is the defined symbol
                // (a path into the payload), the LHS the local name minted.
                name = lexer.trim(rest[0..colon]);
                path = lexer.trim(rest[colon + 1 ..]);
                if (path.len == 0) {
                    try self.reporter.addError(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "Destructure field '{s}' has ':' but no source path — write '{{ {s}: field.path }}'.",
                        .{ name, name },
                    );
                    return error.InvalidBinding;
                }
            }

            // A type-shaped RHS (`x: []string`, `x: ?bool`, `x: {…}`) can
            // never name a field, so it is never a rename — it is the
            // arm's type spec, and the arm's consumer decides what the
            // spec means (a json schema type, a regex conversion). We
            // carry it on type_text with the field path defaulted to the
            // name — the same shape schema mode produces.
            const is_rename = std.mem.indexOfScalar(u8, rest, ':') != null;
            const sigil_type = is_rename and blk: {
                for (path) |ch| {
                    if (ch == '[' or ch == '?' or ch == '*' or ch == '{' or ch == '<') break :blk true;
                }
                break :blk false;
            };
            if (sigil_type) {
                type_text = path;
                path = name;
            }

            // The path's last segment is the auto-pun name; a rename whose
            // local equals it is refused — if you can pun, you must.
            const last_seg = if (std.mem.lastIndexOfScalar(u8, path, '.')) |d| path[d + 1 ..] else path;
            if (!is_rename) name = last_seg;
            if (!sigil_type and is_rename and std.mem.eql(u8, name, last_seg)) {
                try self.reporter.addError(
                    .PARSE001,
                    self.current,
                    indent + 2,
                    "redundant rename '{{ {s}: {s} }}' — the auto-pun already binds '{s}'; write '{{ {s} }}'",
                    .{ name, path, last_seg, path },
                );
                return error.InvalidBinding;
            }

            const name_ok = std.mem.eql(u8, name, "_") or isValidIdentifier(name);
            const path_ok = sigil_type or isValidIdentifier(path) or isValidDottedName(path);
            if (!name_ok or !path_ok) {
                try self.reporter.addError(
                    .PARSE001,
                    self.current,
                    indent + 2,
                    "Invalid destructure '{s}' — write '{{ path }}' or '{{ local: path }}' (a path is identifiers joined by '.').",
                    .{rest},
                );
                return error.InvalidBinding;
            }

            try fields.append(self.allocator, .{
                .name = try self.allocator.dupe(u8, name),
                .path = try self.allocator.dupe(u8, path),
                .type_text = if (type_text) |t| try self.allocator.dupe(u8, t) else null,
                .annotations = try anns.toOwnedSlice(self.allocator),
            });
        }

        if (fields.items.len == 0) {
            try self.reporter.addError(
                .PARSE001,
                self.current,
                indent + 2,
                "Empty destructure binding '{{}}' - name at least one field or bind the payload to a single name.",
                .{},
            );
            return error.InvalidBinding;
        }

        return try fields.toOwnedSlice(self.allocator);
    }

    fn parseBranchContinuationBase(self: *Parser, content: []const u8, indent: usize, location: errors.SourceLocation, link_lines: []const usize) !ast.Continuation {
        // Note: *deref syntax is handled at a higher level, not here

        // Parse: branch [binding] [|> pipeline...]
        // Also handles pattern branches: [pattern expression] binding |> pipeline

        const trimmed_content = lexer.trim(content);

        // Check for pattern branch: [...]  or  raw pattern branch: `...`
        const is_pattern_branch = trimmed_content.len > 0 and trimmed_content[0] == '[';
        const is_raw_branch = trimmed_content.len > 0 and trimmed_content[0] == '`';

        var branch_name: []const u8 = undefined;
        var rest_after_branch: []const u8 = undefined;

        if (is_raw_branch) {
            // Quoted branch name, backtick spelling: `…`. Quoting is source
            // ENCODING — it lets the source express any name (regex ranges,
            // spaces, operators). The INNER content is the name; glyphs never
            // enter the AST. Byte-identical in meaning to the […] spelling.
            var end_pos: usize = 1;
            while (end_pos < trimmed_content.len and trimmed_content[end_pos] != '`') : (end_pos += 1) {}
            if (end_pos >= trimmed_content.len) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "unmatched '`' in quoted branch name",
                    .{},
                );
            }
            branch_name = trimmed_content[1..end_pos];
            rest_after_branch = lexer.trim(trimmed_content[end_pos + 1 ..]);
        } else if (is_pattern_branch) {
            // Pattern branch: find matching ] with bracket counting
            // Quoted branch name, bracket spelling: […] (depth-counted; the
            // content may itself contain brackets). EXACTLY equivalent to the
            // backtick spelling — the INNER content is the name.
            var end_pos: usize = 1;
            if (lexer.scanToCloser(trimmed_content, &end_pos, '[', ']') == null) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "unmatched '[' in quoted branch name",
                    .{},
                );
            }

            // end_pos is one past the matching ']' — inner excludes both glyphs.
            branch_name = trimmed_content[1 .. end_pos - 1];
            rest_after_branch = lexer.trim(trimmed_content[end_pos..]);
        } else {
            // Normal branch: tokenize on space
            var parts = std.mem.tokenizeAny(u8, content, " ");
            branch_name = parts.next() orelse {
                return self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "missing branch name in continuation",
                    .{},
                );
            };
            rest_after_branch = parts.rest();
        }

        // For non-pattern parsing, we still need a tokenizer for the rest
        var parts = std.mem.tokenizeAny(u8, rest_after_branch, " ");

        // Residual arm / dead residual spellings.
        //
        // `|*` (glued) is the callsite residual: it routes unhandled OPTIONAL
        // branches only — required coverage still needs named unguarded arms.
        // `|* Metatype b` filters the residual to a metatype family and binds
        // the metatype record (Transition/Profile/Audit). The arm hugs the
        // pipe: spaced `| *` refused in parseContinuationHead, `|*x` refused
        // here. `?`-leading arm words are the dead spelling — `?` marks
        // optionality at the declaration; the callsite residual is `|*`.
        if (!is_pattern_branch and !is_raw_branch) {
            if (branch_name.len > 0 and branch_name[0] == '?') {
                return self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "arm word '{s}' cannot start with `?` — `?` marks optionality at the declaration; the callsite residual arm is `|*`.",
                    .{branch_name},
                );
            }
            if (branch_name.len > 0 and branch_name[0] == '*' and !std.mem.eql(u8, branch_name, "*")) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "`*{s}` is not an arm spelling — the residual arm is `|*` followed by a space or `|>` (and `| *<binding>` deref is retired).",
                    .{branch_name[1..]},
                );
            }
        }
        if (!is_pattern_branch and !is_raw_branch and std.mem.eql(u8, branch_name, "*")) {
            // Residual continuation: |* [Metatype binding] |> pipeline
            var catchall_metatype: ?[]const u8 = null;
            var binding: ?[]const u8 = null;
            var rest = parts.rest();

            if (parts.peek()) |next| {
                if (std.mem.eql(u8, next, "Transition") or
                    std.mem.eql(u8, next, "Profile") or
                    std.mem.eql(u8, next, "Audit"))
                {
                    catchall_metatype = try self.allocator.dupe(u8, next);
                    _ = parts.next(); // consume metatype

                    // Metatype requires a binding or explicit _ discard
                    // e.g., |* Transition t |> ... or |* Audit _ |> ...
                    if (parts.peek()) |binding_name| {
                        if (std.mem.startsWith(u8, binding_name, "|>")) {
                            return self.fail(
                                .PARSE001,
                                self.current,
                                indent + 2,
                                "Metatype '{s}' requires a binding (e.g., |* {s} t |>) or explicit discard (|* {s} _ |>).",
                                .{ catchall_metatype.?, catchall_metatype.?, catchall_metatype.? },
                            );
                        }
                        // Validate binding is a valid identifier (or _ for discard)
                        if (!std.mem.eql(u8, binding_name, "_") and !lexer.isValidIdentifier(binding_name)) {
                            try self.reporter.addError(
                                .PARSE001,
                                self.current,
                                indent + 2,
                                "Invalid binding '{s}'. Bindings must be valid identifiers or '_' for discard.",
                                .{binding_name},
                            );
                            return error.InvalidBinding;
                        }
                        // Reject a user `_blah` binding (not bare `_`): neither
                        // a discard nor a real name.
                        try self.rejectLeadingUnderscoreBinding(binding_name, self.current, "binding");
                        binding = try self.allocator.dupe(u8, binding_name);
                        _ = parts.next(); // consume binding
                    } else {
                        return self.fail(
                            .PARSE001,
                            self.current,
                            indent + 2,
                            "Metatype '{s}' requires a binding (e.g., |* {s} t |>) or explicit discard (|* {s} _ |>).",
                            .{ catchall_metatype.?, catchall_metatype.?, catchall_metatype.? },
                        );
                    }
                    rest = parts.rest();
                } else if (std.mem.eql(u8, next, "_")) {
                    // `|* _ |>` — explicit discard of the residual position.
                    _ = parts.next();
                    rest = parts.rest();
                } else if (next.len > 0 and next[0] != '|') {
                    // A bare word after `|*` is not a binding — the residual
                    // carries no nameable payload; binding goes through a
                    // metatype record (`|* Audit e |>`). Refusing beats
                    // silently dropping the word the author thought bound.
                    return self.fail(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "`|* {s}` binds nothing — a bare residual takes no binding. Bind the residual record through a metatype (e.g., `|* Audit e |>`) or drop the word.",
                        .{next},
                    );
                }
            }

            const catch_all_branch = try self.allocator.dupe(u8, "*");
            try self.context_stack.append(self.allocator, .{
                .in_continuation = .{
                    .branch = catch_all_branch,
                    .binding = binding,
                },
            });
            defer {
                _ = self.context_stack.pop();
                self.allocator.free(catch_all_branch);
            }

            // Pay-for-nothing rule: the residual arm at the dispatch site
            // disables comptime elision and routes unhandled branches into a
            // handler. That's a real runtime cost (struct construction for
            // metatype variants, routing for bare). If the consumer doesn't
            // engage — body is pure `_` discard — they paid the cost for zero
            // information gain. Strictly worse than the no-residual default.
            //
            // Rule: residual body must do real work. `|* |> _` and
            // `|* Metatype _ |> _` are rejected; `|* Metatype t |> body` and
            // `|* Metatype _ |> work(...)` are accepted (the latter because
            // the body does work even though the binding is discarded).
            //
            // See `docs/EFFECT_BRANCHES.md` "Dispatch-site catch-all rules".
            if (std.mem.indexOf(u8, rest, "|>")) |idx| {
                const after = std.mem.trim(u8, rest[idx + 2 ..], " \t");
                if (std.mem.eql(u8, after, "_")) {
                    return self.fail(
                        .KORU026,
                        self.current,
                        indent + 2,
                        "pay-for-nothing residual arm: body discards without engagement. Either remove the arm (unhandled optional branches are already no-ops) or use a metatype-bound form that does work (e.g., `|* Transition t |> log(t)`).",
                        .{},
                    );
                }
            }

            // Parse step if present
            var step: ?ast.Step = null;

            if (std.mem.indexOf(u8, rest, "|>")) |_| {
                // Residual `|* ...` body — branch handler body, `_` allowed as sole step.
                const steps = try self.parsePipelineSteps(rest, true, location);
                defer self.allocator.free(steps);
                if (steps.len > 0) {
                    step = steps[0];
                }
            }

            return ast.Continuation{
                .branch = try self.allocator.dupe(u8, "*"), // Special branch name for the residual arm
                .binding = binding,
                .binding_type = .branch_payload,
                .is_catchall = true,
                .catchall_metatype = catchall_metatype,
                .condition = null,
                .condition_expr = null,
                .node = step,
                .indent = indent,
                .continuations = &[_]ast.Continuation{},
                .location = location,
            };
        }

        // Normal branch continuation - validate branch name is a valid identifier.
        // Pattern branches ([...]) and raw pattern branches (`...`) skip this
        // check - the pattern is opaque data for transforms, not an identifier.
        if (!is_pattern_branch and !is_raw_branch and !std.mem.eql(u8, branch_name, "?")) {
            try self.rejectSnakeName(branch_name, self.current - 1, "branch");
        }
        if (!is_pattern_branch and !is_raw_branch and !isValidIdentifier(branch_name)) {
            return self.fail(
                .PARSE003,
                self.current,
                indent + 2,
                "invalid branch name '{s}' - must be a valid identifier",
                .{branch_name},
            );
        }

        const owned_branch = try self.allocator.dupe(u8, branch_name);
        errdefer self.allocator.free(owned_branch);

        // Check for binding (with optional annotations like r[mutable])
        var binding: ?[]const u8 = null;
        var binding_annotations: [][]const u8 = &[_][]const u8{};
        var destructure: []const ast.DestructureField = &.{};
        var destructure_named: bool = false;
        var produce: []const ast.DestructureField = &.{};
        var rest = parts.rest();
        var named_group = false;
        var fused_head: ?[]const u8 = null;

        // Named group: `| ok my:{ ... }` or `| ok my: { ... }` — `my` binds
        // the whole payload and the braces are a field list (schema), not a
        // projection.
        if (parts.peek()) |tok0| {
            if (std.mem.indexOfScalar(u8, tok0, ':')) |ci| {
                const cand = tok0[0..ci];
                const after = tok0[ci + 1 ..];
                if (isValidIdentifier(cand) and after.len > 0 and after[0] == '{') {
                    _ = parts.next(); // fused `my:{...`
                    if (!std.mem.eql(u8, cand, "_")) binding = cand;
                    named_group = true;
                    fused_head = after;
                } else if (isValidIdentifier(cand) and after.len == 0) {
                    _ = parts.next(); // spaced `my:` — brace must follow
                    const ahead = lexer.trim(parts.rest());
                    if (ahead.len > 0 and ahead[0] == '{') {
                        if (!std.mem.eql(u8, cand, "_")) binding = cand;
                        named_group = true;
                    }
                }
            }
        }

        if (fused_head != null or (parts.peek() != null and parts.peek().?.len > 0 and parts.peek().?[0] == '{')) {
            {
                // Shape-destructure at the binding position:
                //   | found { name, age: i64, user: { city } } |> ...
                // Consume whitespace tokens until the brace depth closes, then
                // parse the collected text recursively. Fields bind the
                // payload's same-named fields — by NAME, never by position.
                var collected = try std.ArrayList(u8).initCapacity(self.allocator, 64);
                defer collected.deinit(self.allocator);
                var depth: i32 = 0;
                if (fused_head) |fh| {
                    try collected.appendSlice(self.allocator, fh);
                    for (fh) |ch| {
                        if (ch == '{') depth += 1;
                        if (ch == '}') depth -= 1;
                    }
                }
                var closed = depth == 0 and fused_head != null;
                while (!closed and parts.peek() != null) {
                    const tok = parts.next().?;
                    if (collected.items.len > 0) try collected.append(self.allocator, ' ');
                    try collected.appendSlice(self.allocator, tok);
                    for (tok) |ch| {
                        if (ch == '{') depth += 1;
                        if (ch == '}') depth -= 1;
                    }
                    if (depth == 0) {
                        closed = true;
                        break;
                    }
                }
                if (!closed or depth != 0) {
                    try self.reporter.addError(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "Unclosed '{{' in destructure binding.",
                        .{},
                    );
                    return error.InvalidBinding;
                }
                const text = collected.items;
                // Strip the outer braces and parse the field list — schema
                // mode inside a named group, projection mode otherwise.
                destructure = try self.parseDestructureFields(lexer.trim(text[1 .. text.len - 1]), indent, named_group);
                if (named_group) destructure_named = true;
                rest = parts.rest();
            }
        }

        if (destructure.len == 0) {
            // `{` AFTER a binding is the produce literal — `! each i { f }`
            // — schema-mode field list: `name` pun / `name: expr` in scope.
            // Checked inside the binding branch below once `binding` is set.
            if (parts.peek()) |next| {
                if (!std.mem.startsWith(u8, next, "|>") and !std.mem.startsWith(u8, next, "=>") and
                    !std.mem.startsWith(u8, next, "->") and
                    !std.mem.startsWith(u8, next, "@") and !std.mem.eql(u8, next, "when"))
                {
                    // Check if binding has annotations: identifier[ann1|ann2|...]
                    var identifier: []const u8 = next;

                    if (std.mem.indexOf(u8, next, "[")) |bracket_start| {
                        // Has annotations - split into identifier and annotation parts
                        identifier = next[0..bracket_start];

                        // Find closing bracket
                        if (std.mem.indexOf(u8, next, "]")) |bracket_end| {
                            if (bracket_end > bracket_start + 1) {
                                // Parse annotations between [ and ]
                                const ann_str = next[bracket_start + 1 .. bracket_end];
                                var ann_list = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
                                errdefer {
                                    for (ann_list.items) |ann| {
                                        self.allocator.free(ann);
                                    }
                                    ann_list.deinit(self.allocator);
                                }

                                var ann_iter = std.mem.splitScalar(u8, ann_str, '|');
                                while (ann_iter.next()) |ann| {
                                    const trimmed_ann = lexer.trim(ann);
                                    if (trimmed_ann.len > 0) {
                                        try self.refuseCompilerMark(trimmed_ann, self.current, indent + 2);
                                        try ann_list.append(self.allocator, try self.allocator.dupe(u8, trimmed_ann));
                                    }
                                }
                                binding_annotations = try ann_list.toOwnedSlice(self.allocator);
                            }
                        } else {
                            // Unclosed bracket
                            try self.reporter.addError(
                                .PARSE001,
                                self.current,
                                indent + 2,
                                "Unclosed bracket in binding annotation '{s}'.",
                                .{next},
                            );
                            return error.InvalidBinding;
                        }
                    }

                    // Validate that the identifier part is valid
                    if (!lexer.isValidIdentifier(identifier)) {
                        try self.reporter.addError(
                            .PARSE001,
                            self.current,
                            indent + 2,
                            "Invalid binding '{s}'. Bindings must be valid identifiers. Use '|>' for pipelines.",
                            .{identifier},
                        );
                        return error.InvalidBinding;
                    }
                    // Single-underscore-identifier validation lives in the
                    // existing isValidIdentifier check above. Reject a user
                    // `_blah` binding (not bare `_`): it is neither a discard nor
                    // a real name, and it dodges the unused-binding wall.
                    try self.rejectLeadingUnderscoreBinding(identifier, self.current, "binding");
                    // This is a binding
                    binding = try self.allocator.dupe(u8, identifier);
                    _ = parts.next(); // consume it
                    rest = parts.rest();
                }
            }
        }

        // Stage chain: `! each BINDING (when EXPR | { FIELDS })*` — bind,
        // then filter/project stages in text order. A `when` before the
        // `{ }` guards the binding scope (`condition`); after, the produced
        // scope (`post_condition`). One `{ }` stage per arm for now — the
        // stage-list AST generalizes the chain.
        var condition: ?[]const u8 = null;
        var post_condition: ?[]const u8 = null;
        while (parts.peek()) |stage_tok| {
            if (stage_tok.len > 0 and stage_tok[0] == '{') {
                // `{` after the binding is the produce literal —
                // `! each i { f, g: e }` — a field list (`name` pun /
                // `name: expr`), not a destructure.
                if (produce.len > 0) {
                    try self.reporter.addError(
                        .PARSE001,
                        self.current,
                        indent + 2,
                        "Second projection stage in one arm — one `{{ ... }}` produce per `! each` arm for now.",
                        .{},
                    );
                    return error.InvalidBinding;
                }
                var collected = try std.ArrayList(u8).initCapacity(self.allocator, 64);
                defer collected.deinit(self.allocator);
                var depth: i32 = 0;
                var closed = false;
                while (parts.peek() != null) {
                    const tok = parts.next().?;
                    if (collected.items.len > 0) try collected.append(self.allocator, ' ');
                    try collected.appendSlice(self.allocator, tok);
                    for (tok) |ch| {
                        if (ch == '{') depth += 1;
                        if (ch == '}') depth -= 1;
                    }
                    if (depth == 0) {
                        closed = true;
                        break;
                    }
                }
                if (closed) {
                    const text = collected.items;
                    produce = try self.parseDestructureFields(lexer.trim(text[1 .. text.len - 1]), indent, true);
                    // Must-pun: a `name: name` self-rename has a shorter
                    // spelling — `{ i }`. `:` is for renames and computations
                    // (`{ i: i + 1 }`, `{ x: it.k }`), never the same name twice.
                    for (produce) |pf| {
                        if (pf.type_text) |t| {
                            if (std.mem.eql(u8, pf.name, lexer.trim(t))) {
                                try self.reporter.addError(
                                    .PARSE001,
                                    self.current,
                                    indent + 2,
                                    "Redundant rename '{s}: {s}' in a produce stage — write '{{ {s} }}' (the pun already means this).",
                                    .{ pf.name, t, pf.name },
                                );
                                return error.InvalidBinding;
                            }
                        }
                    }
                    rest = parts.rest();
                    parts = std.mem.tokenizeAny(u8, rest, " ");
                    continue;
                }
                break;
            } else if (std.mem.eql(u8, stage_tok, "when")) {
                _ = parts.next(); // consume "when"

                // Find where the condition ends: at the earliest arm-body
                // delimiter — `|>` chain, `->` produce, `=>` branch
                // construct, or the produce stage's `{`. A `when` guard can
                // precede any of them (`when g |> body`, `when g -> value`,
                // `when g => branch`, `when g { f }`); none of those glyphs
                // is a legal expression operator, so the earliest top-level
                // occurrence unambiguously ends the guard. (320_137: omitting
                // `=>` swallowed `=> catalog` into the condition and emit
                // pasted `if (p == 0 => catalog)`.)
                const remaining = parts.rest();
                const pipe_idx = std.mem.indexOf(u8, remaining, "|>");
                const arrow_idx = indexOfTopLevelHeadArrow(remaining); // `=>` or `->`
                const brace_idx = indexOfTopLevelBrace(remaining); // `{` produce stage
                var end_idx: ?usize = null;
                for ([_]?usize{ pipe_idx, arrow_idx, brace_idx }) |cand| {
                    if (cand) |c| end_idx = if (end_idx) |e| @min(e, c) else c;
                }

                const condition_str = if (end_idx) |idx|
                    lexer.trim(remaining[0..idx])
                else
                    lexer.trim(remaining);

                if (condition_str.len == 0) {
                    if (binding) |b| self.allocator.free(b);
                    return self.fail(
                        .PARSE003,
                        self.current,
                        indent + 2,
                        "missing condition after 'when'",
                        .{},
                    );
                }

                // Reject `when (X)` — outer parens enclosing the whole expression
                // are redundant (`when` already delimits the condition). Inner
                // parens for sub-expression grouping stay legal: detect by
                // matching the opening `(` and checking it closes on the very
                // last character of the trimmed condition.
                if (condition_str[0] == '(') {
                    var paren_depth: i32 = 0;
                    var matched_at: ?usize = null;
                    for (condition_str, 0..) |c, i| {
                        if (c == '(') {
                            paren_depth += 1;
                        } else if (c == ')') {
                            paren_depth -= 1;
                            if (paren_depth == 0) {
                                matched_at = i;
                                break;
                            }
                        }
                    }
                    if (matched_at) |m| {
                        if (m == condition_str.len - 1) {
                            if (binding) |b| self.allocator.free(b);
                            try errors.redundantWhenParens(
                                &self.reporter,
                                location.line,
                                indent + 2,
                                condition_str,
                            );
                            return error.ParseError;
                        }
                    }
                }

                const cond_dupe = try self.allocator.dupe(u8, condition_str);
                if (produce.len == 0) {
                    if (condition != null) {
                        self.allocator.free(cond_dupe);
                        try self.reporter.addError(
                            .PARSE001,
                            self.current,
                            indent + 2,
                            "Second 'when' before any projection — combine the guards with 'and'.",
                            .{},
                        );
                        return error.InvalidBinding;
                    }
                    condition = cond_dupe;
                } else {
                    if (post_condition != null) {
                        self.allocator.free(cond_dupe);
                        try self.reporter.addError(
                            .PARSE001,
                            self.current,
                            indent + 2,
                            "Second 'when' after the projection — combine the guards with 'and'.",
                            .{},
                        );
                        return error.InvalidBinding;
                    }
                    post_condition = cond_dupe;
                }

                // Update rest to skip past the condition — preserving the
                // delimiter (`|>` / `->` / `=>` / `{`) so the arm body or the
                // next stage parses downstream.
                rest = if (end_idx) |idx| remaining[idx..] else "";
                parts = std.mem.tokenizeAny(u8, rest, " ");
                continue;
            }
            break;
        }

        // Parse the condition expression if we have one
        var condition_expr: ?*ast.Expression = null;
        if (condition) |cond_str| {
            // LENIENT parse() on purpose, never parseAll(): is-guard text
            // (`e is Player`, `e is not Boss`) is not an expression — the
            // std/store transform rewrites it after this parse accepts the
            // prefix. parseAll() would reject the whole guard (690_298).
            var expr_parser = expression_parser.ExpressionParser.init(self.allocator, cond_str);
            defer expr_parser.deinit();

            // On failure the expression parser has freed its own partial tree
            // (errdefer pass); the binding and condition dupes are ours to
            // drop. fail() formats the message synchronously, so it must run
            // while cond_str is still alive — free after, return its error.
            condition_expr = expr_parser.parse() catch |err| {
                if (binding) |b| self.allocator.free(b);
                const e = self.fail(
                    .PARSE003,
                    self.current,
                    indent + 2,
                    "invalid when condition '{s}': {s}",
                    .{ cond_str, @errorName(err) },
                );
                self.allocator.free(cond_str);
                return e;
            };
        }

        // Parse step if present. A body is introduced by one of three glyphs,
        // each fixed by the producing event's declaration (see
        // `project_effect_resume_value_syntax`):
        //   `->`  produce the single payload (function-like; the resume value
        //         of a `-> T` effect arm, or a single-payload event's output).
        //   `|>`  chain a step (invocation / void continuation) — NEVER a value.
        //   `=>`  construct a branch (for an event declared with branches).
        var step: ?ast.Step = null;

        // `->` produce body: a single produce expression on the same line; the
        // emitter returns it directly (resume value / bare return). Detected on
        // a comment-stripped view so a `->` inside a trailing `// ...` comment
        // is never mistaken for a producer, and only when neither `|>` nor `=>`
        // is present — those are the chain/branch body-introducers and take
        // precedence; a standalone `->` is the produce case.
        {
            const rest_nc = stripTrailingLineComment(rest);
            if (std.mem.indexOf(u8, rest_nc, "|>") == null and
                std.mem.indexOf(u8, rest_nc, "=>") == null)
            {
                if (indexOfTopLevelArrow(rest_nc)) |arrow_at| {
                    const produced = lexer.trim(rest_nc[arrow_at + 2 ..]);
                    if (produced.len > 0) {
                        // Produce-is-the-call sugar: `-> mix(x: p)` resumes with
                        // the single payload produced by the event call. Parse it
                        // as an invocation so the emitter emits the handler call
                        // and returns its value; otherwise it's a Zig expression.
                        if (namedRecordProduceBrace(produced) != null) {
                            // `-> response { status: 200, … }` NAMES the outcome
                            // it produces. Must be asked BEFORE looksLikeInvocation,
                            // which claims the same spelling for a Source-block call.
                            step = ast.Step{ .branch_constructor = try self.parseBranchConstructorWithContext(produced) };
                        } else if (looksLikeInvocation(produced)) {
                            step = ast.Step{ .invocation = try self.parseEventInvocation(produced) };
                        } else if (struct_literal.isKoruStructLiteral(produced) or
                            struct_literal.isFieldPunningLiteral(produced))
                        {
                            // `-> { skip: v }` / `-> { p.x, p.y }` is a RECORD
                            // produce, not raw host code. Wrap it as a bare-return
                            // branch constructor — the same node the same-line
                            // produce path builds — so the record lowers through the
                            // shared struct-literal path for every emitter instead of
                            // leaking a verbatim `return { ... }`. Braced plain
                            // expressions (`{ a + b }`) and scalars fall through to
                            // `.expression`, which is correct for them.
                            step = ast.Step{ .branch_constructor = .{
                                .branch_name = try self.allocator.dupe(u8, ""),
                                .fields = &.{},
                                .plain_value = try self.allocator.dupe(u8, produced),
                                .has_expressions = true,
                                .is_bare_return = true,
                            } };
                        } else {
                            step = ast.Step{ .expression = try self.allocator.dupe(u8, produced) };
                        }
                    }
                }
            }
        }

        if (step == null and (std.mem.indexOf(u8, rest, "|>") != null or std.mem.indexOf(u8, rest, "=>") != null)) {
            // Check for multi-line branch constructor in the pipeline
            var full_rest = rest;
            var allocated_rest: ?[]u8 = null;
            defer if (allocated_rest) |ar| self.allocator.free(ar);

            // If the line leaves brace depth open, collect multi-line content.
            // BRACE-AWARE: the gatherer tracks net depth (quote-aware) and
            // stops the moment the block actually closes — whether on a bare
            // `}` line or mid-line (`} |> self { … }`). The old indent-only
            // heuristic ("stop only on a standalone `}`; swallow shallower
            // lines that contain any `}`") silently consumed a FOLLOWING
            // branch line whenever an inline block closed mid-line, dropping
            // that branch's header and binding (pinned by 210_139).
            var is_multiline_source_block = false;
            if (std.mem.indexOf(u8, rest, "{") != null and netBraces(rest) > 0) {
                is_multiline_source_block = true;
                var rest_buf = try std.ArrayList(u8).initCapacity(self.allocator, 256);
                defer rest_buf.deinit(self.allocator);
                try rest_buf.appendSlice(self.allocator, rest);

                var brace_depth: i32 = netBraces(rest);
                while (self.current < self.lines.len and brace_depth > 0) {
                    const next_line = self.lines[self.current];
                    const next_indent = lexer.getIndent(next_line);
                    const next_trimmed = lexer.trim(next_line);

                    // Source-block text may be shallower than the branch that
                    // opened it (Ward: `| cfg` at 8 spaces, HTML at 4). Stop
                    // early only for a sibling continuation (`|` / `!`), not
                    // for block text. 210_139 still holds: brace depth, not
                    // indent, decides when the block itself has closed.
                    if (next_indent < indent and next_trimmed.len > 0 and (next_trimmed[0] == '|' or next_trimmed[0] == '!') and std.mem.indexOf(u8, next_trimmed, "}") == null) {
                        break;
                    }

                    // Add this line to our content (preserve newlines for Source blocks!)
                    try rest_buf.appendSlice(self.allocator, "\n");
                    try rest_buf.appendSlice(self.allocator, next_trimmed);
                    brace_depth += netBraces(next_trimmed);
                    self.current += 1;
                }

                allocated_rest = try rest_buf.toOwnedSlice(self.allocator);
                full_rest = allocated_rest.?;
            }

            // FIX: Handle multi-line function calls in pipelines
            // If we have unbalanced parentheses (more '(' than ')'), collect lines until balanced
            // Example:
            //   | done a |> step_b(
            //       a: a.result,
            //       b: 20)
            //       | done b |> ...  (nested continuation - MORE indented)
            // QUOTE-AWARE: parens inside string/char literals are text, not
            // structure. A quote-blind count saw `if(c == '(')` as unbalanced
            // and swallowed the following branch lines (pinned by 210_122).
            if (!is_multiline_source_block) {
                var paren_depth: i32 = netParens(full_rest);

                if (paren_depth > 0) {
                    // Unbalanced parens - collect lines until balanced
                    var rest_buf = try std.ArrayList(u8).initCapacity(self.allocator, 256);
                    defer rest_buf.deinit(self.allocator);
                    try rest_buf.appendSlice(self.allocator, full_rest);

                    while (self.current < self.lines.len and paren_depth > 0) {
                        const next_line = self.lines[self.current];
                        const next_trimmed = lexer.trim(next_line);

                        // Skip empty lines
                        if (next_trimmed.len == 0) {
                            self.current += 1;
                            continue;
                        }

                        // Count parens in this line (quote-aware, see above)
                        paren_depth += netParens(next_trimmed);

                        // Add this line to our content (with space separator)
                        try rest_buf.appendSlice(self.allocator, " ");
                        try rest_buf.appendSlice(self.allocator, next_trimmed);
                        self.current += 1;
                    }

                    if (allocated_rest) |ar| self.allocator.free(ar);
                    allocated_rest = try rest_buf.toOwnedSlice(self.allocator);
                    full_rest = allocated_rest.?;
                }
            }

            // After collecting multi-line Source block, parse the event's output branches
            // The cursor is now past the }, pointing at lines like | row |> ...
            // Only collect continuations MORE indented than this branch - siblings stay at parent level
            if (is_multiline_source_block) {
                // Push continuation context so Source blocks can capture the binding
                try self.context_stack.append(self.allocator, .{
                    .in_continuation = .{
                        .branch = owned_branch,
                        .binding = binding,
                    },
                });
                defer _ = self.context_stack.pop();

                // Use strict mode: only collect continuations MORE indented than this branch
                const source_block_continuations = try self.parseContinuationsWithMode(indent, true);
                // Source-block branch body — `_` allowed as sole step.
                //
                // A `: name -> produce` tail on the close line (`}: f -> {...}`)
                // is the bare-return produce, the SAME node the same-line path
                // below builds: `->` is not a `|>` chain delimiter, so without
                // this strip the invocation parser's arg scan silently swallows
                // it (return_binding kept, produce dropped). Detect at top
                // level — the arrow sits between the block's `}` and the
                // produce, both at depth 0.
                var produce_tail: ?[]const u8 = null;
                {
                    const full_nc = stripTrailingLineComment(full_rest);
                    if (indexOfTopLevelArrow(full_nc)) |aidx| {
                        const pt = lexer.trim(full_nc[aidx + 2 ..]);
                        if (pt.len > 0) {
                            produce_tail = pt;
                            full_rest = lexer.trim(full_nc[0..aidx]);
                        }
                    }
                }

                const steps_inner = try self.parsePipelineSteps(full_rest, true, location);
                defer self.allocator.free(steps_inner);
                if (steps_inner.len > 0) {
                    // Build chain when body has multiple steps (e.g. `step1() |> step2 { ... }`).
                    // Without this, steps_inner[1..] were silently discarded, dropping any
                    // binding usage in the chain tail and producing false KORU100 errors.
                    // Mirrors the chain-build pattern in the non-multi-line path below.
                    var current_nested: []const ast.Continuation = source_block_continuations;
                    if (produce_tail) |pt| {
                        const conts = try self.allocator.alloc(ast.Continuation, 1);
                        // A `->` produce rides on the final chain step's
                        // line — the last link when the stitch recorded
                        // one, else the head stamp.
                        conts[0] = try self.bareReturnContinuation(pt, indent, self.chainLinkLocation(location, link_lines, if (steps_inner.len > 0) steps_inner.len - 1 else 0), current_nested);
                        current_nested = conts;
                    }

                    if (steps_inner.len > 1) {
                        current_nested = try self.chainTrailingSteps(steps_inner, current_nested, indent, location, link_lines);
                    }

                    return ast.Continuation{
                        .branch = owned_branch,
                        .binding = binding,
                        .destructure = destructure,
                        .destructure_named = destructure_named,
                        .produce = produce,
                        .binding_annotations = binding_annotations,
                        .binding_type = .branch_payload,
                        .condition = condition,
                        .post_condition = post_condition,
                        .condition_expr = condition_expr,
                        .node = steps_inner[0],
                        .indent = indent,
                        .continuations = current_nested,
                        .location = location,
                    };
                }
            }

            // `|>` is inline glue — branch handler body must be on the same line.
            const after_pipe = blk: {
                if (std.mem.indexOf(u8, full_rest, "|>")) |pipe_idx| {
                    break :blk lexer.trim(full_rest[pipe_idx + 2 ..]);
                }
                break :blk full_rest;
            };

            if (after_pipe.len == 0) {
                try self.reporter.addErrorWithHintAndSpan(
                    .PARSE001,
                    location.line,
                    location.column,
                    2,
                    "Branch handler body must follow '|>' on the same line",
                    .{},
                    "Put the step inline after `|>`, e.g. `| ok x |> show(v: x)`. Multi-line argument lists may continue on following lines only when the call starts on the `|>` line.",
                    .{},
                );
                return error.ParseError;
            }

            // Push continuation context so Source blocks can capture the binding
            try self.context_stack.append(self.allocator, .{
                .in_continuation = .{
                    .branch = owned_branch,
                    .binding = binding,
                },
            });
            defer _ = self.context_stack.pop();

            // Handle multi-line source blocks in continuations
            // If full_rest ends with { (after trimming), collect lines until matching }
            const trimmed_rest = lexer.trim(full_rest);
            log_debug("[DEBUG] parseBranchContinuationBase: trimmed_rest='{s}' ends_with_brace={}\n", .{ trimmed_rest, trimmed_rest.len > 0 and trimmed_rest[trimmed_rest.len - 1] == '{' });
            if (trimmed_rest.len > 0 and trimmed_rest[trimmed_rest.len - 1] == '{') {
                // Multi-line source block - collect content
                var source_buf = try std.ArrayList(u8).initCapacity(self.allocator, 256);
                defer source_buf.deinit(self.allocator);

                // Start with the opening line
                try source_buf.appendSlice(self.allocator, full_rest);
                try source_buf.append(self.allocator, '\n');

                // Collect lines until we find matching }
                var brace_depth: i32 = 1;
                while (self.current < self.lines.len and brace_depth > 0) {
                    const src_line = self.lines[self.current];
                    const src_trimmed = lexer.trim(src_line);

                    // Count braces (skip braces in strings/comments)
                    brace_depth += lexer.countBraceDepthChange(src_trimmed);

                    try source_buf.appendSlice(self.allocator, src_line);
                    try source_buf.append(self.allocator, '\n');
                    self.current += 1;
                }

                if (allocated_rest) |ar| self.allocator.free(ar);
                allocated_rest = try source_buf.toOwnedSlice(self.allocator);
                full_rest = allocated_rest.?;
            }

            // File-source step: the arm's chain tail carries a file closure
            // (`|> ... |> fmt.blk <file>"path"`), the file twin of the `{`
            // source block above. Strip the leading `|>` and route through
            // parsePipelineContinuationBase, which builds the source step and
            // its `: bind` / `|>` continuation tail. The arm's own
            // branch/binding are then merged onto that step.
            if (findFileSourceMarker(full_rest)) |_| {
                const stripped = if (std.mem.startsWith(u8, lexer.trim(full_rest), "|>"))
                    lexer.trim(lexer.trim(full_rest)[2..])
                else
                    lexer.trim(full_rest);
                // `stripped` consumed the leading `|>` — link_lines indexes
                // the ORIGINAL rest's delimiters, so it is off-by-one here.
                // And the continuation this returns IS the arm head (branch
                // merged on below): its `|` stands on the head line — the
                // `location` stamp an empty link_lines yields — not the first
                // chain link's line.
                var pipe_cont = try self.parsePipelineContinuationBase(stripped, indent, location, &.{});
                pipe_cont.branch = owned_branch;
                pipe_cont.binding = binding;
                pipe_cont.destructure = destructure;
                pipe_cont.destructure_named = destructure_named;
                pipe_cont.produce = produce;
                pipe_cont.binding_annotations = binding_annotations;
                pipe_cont.binding_type = .branch_payload;
                pipe_cont.condition = condition;
                pipe_cont.post_condition = post_condition;
                pipe_cont.condition_expr = condition_expr;
                if (allocated_rest) |ar| self.allocator.free(ar);
                return pipe_cont;
            }

            // A trailing top-level `-> produce` on the LAST step of the arm's
            // chain (`| else |> f(x): v -> g(v)`) is the bare-return produce
            // arm — same chain-tail grammar parseInlineContinuation strips for
            // flow-level chains (020_030). `->` is not a chain delimiter, so it
            // rides on the final segment; without this strip the invocation
            // parser's arg scan silently swallowed it (return_binding kept,
            // produce dropped). Detect on a comment-stripped view.
            var produce_tail: ?[]const u8 = null;
            {
                const full_nc = stripTrailingLineComment(full_rest);
                if (indexOfTopLevelArrow(full_nc)) |aidx| {
                    const pt = lexer.trim(full_nc[aidx + 2 ..]);
                    if (pt.len > 0) {
                        produce_tail = pt;
                        full_rest = lexer.trim(full_nc[0..aidx]);
                    }
                }
            }

            // Branch handler body — `_` allowed as sole step.
            const steps = try self.parsePipelineSteps(full_rest, true, location);
            defer self.allocator.free(steps);

            // The stripped produce becomes the innermost continuation of the
            // chain: a bare-return branch_constructor (the same node the
            // subflow-head `head(): v -> expr` produce uses).
            const produce_conts: []const ast.Continuation = if (produce_tail) |pt| blk: {
                const conts = try self.allocator.alloc(ast.Continuation, 1);
                // A `->` produce rides on the final chain step's line —
                // the last link when the stitch recorded one, else the
                // head stamp.
                conts[0] = try self.bareReturnContinuation(pt, indent, self.chainLinkLocation(location, link_lines, if (steps.len > 0) steps.len - 1 else 0), &.{});
                break :blk conts;
            } else &[_]ast.Continuation{};

            if (steps.len > 0) {
                step = steps[0];

                if (steps.len == 1 and produce_tail != null) {
                    return ast.Continuation{
                        .branch = owned_branch,
                        .binding = binding,
                        .destructure = destructure,
                        .destructure_named = destructure_named,
                        .produce = produce,
                        .binding_annotations = binding_annotations,
                        .binding_type = .branch_payload,
                        .condition = condition,
                        .post_condition = post_condition,
                        .condition_expr = condition_expr,
                        .node = step,
                        .indent = indent,
                        .continuations = produce_conts,
                        .location = location,
                    };
                }

                // FIX: Chain additional steps as nested continuations
                // | done |> step1 |> step2 |> step3 should create:
                //   Continuation(step1) -> Continuation(step2) -> Continuation(step3)
                if (steps.len > 1) {
                    // Build chain from back to front; a stripped `-> produce`
                    // sits innermost, attached to the final step.
                    const current_nested: []const ast.Continuation = try self.chainTrailingSteps(steps, produce_conts, indent, location, link_lines);

                    // Return continuation with first step and chained nested continuations
                    return ast.Continuation{
                        .branch = owned_branch,
                        .binding = binding,
                        .destructure = destructure,
                        .destructure_named = destructure_named,
                        .produce = produce,
                        .binding_annotations = binding_annotations,
                        .binding_type = .branch_payload,
                        .condition = condition,
                        .post_condition = post_condition,
                        .condition_expr = condition_expr,
                        .node = step,
                        .indent = indent,
                        .continuations = current_nested, // Points to steps[1] -> steps[2] -> ...
                        .location = location,
                    };
                }
            }
        }

        return ast.Continuation{
            .branch = owned_branch,
            .binding = binding,
            .destructure = destructure,
            .destructure_named = destructure_named,
            .produce = produce,
            .binding_annotations = binding_annotations,
            .binding_type = .branch_payload, // Parser always uses branch_payload; backend determines transition semantics
            .condition = condition,
            .post_condition = post_condition,
            .condition_expr = condition_expr,
            .node = step,
            .indent = indent,
            .continuations = &[_]ast.Continuation{}, // Will be filled by caller
            // The head stamp stays: this continuation IS the `| branch` arm —
            // its `|` stands on the head line. Only chain LINKS (the `|>`
            // steps inside the arm body) carry per-link lines; the same holds
            // for the arm-head returns above and the `|*` residual head.
            .location = location,
        };
    }

    fn parseNestedContinuations(self: *Parser, parent_indent: usize) ![]ast.Continuation {
        var continuations = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 8);
        errdefer {
            for (continuations.items) |*cont| {
                cont.deinit(self.allocator);
            }
            continuations.deinit(self.allocator);
        }

        // Look for continuation lines at greater indentation
        const saved_current = self.current;
        while (self.current < self.lines.len) {
            const line = self.lines[self.current];

            if (lexer.isCommentLine(line)) {
                switch (try self.chainCommentDisposition()) {
                    .refused => return error.ParseError,
                    .trivia => {
                        self.current += 1;
                        continue;
                    },
                    .end => break,
                }
            }

            // Check if this is a continuation line
            if (!lexer.isContinuationLine(line)) break;

            const indent = lexer.getIndent(line);

            // Only take continuations with greater indentation than parent
            if (indent <= parent_indent) break;

            // Parse this continuation and its nested ones
            self.current += 1;
        }

        // Now parse them in a second pass to avoid circular dependencies
        const end_current = self.current;
        self.current = saved_current;

        while (self.current < end_current) {
            const line = self.lines[self.current];

            // Skip comment lines
            if (lexer.isCommentLine(line)) {
                self.current += 1;
                continue;
            }

            if (!lexer.isContinuationLine(line)) break;

            const indent = lexer.getIndent(line);
            if (indent <= parent_indent) break;

            self.current += 1;
            const cont = try self.parseContinuationInternal(indent, parent_indent, self.getLineLocation(self.current - 1, indent));
            try continuations.append(self.allocator, cont);
        }

        return continuations.toOwnedSlice(self.allocator);
    }

    fn parseBranchContinuation(self: *Parser, content: []const u8, indent: usize, location: errors.SourceLocation) !ast.Continuation {
        var cont = try self.parseBranchContinuationBase(content, indent, location, &.{});

        // Advance cursor to look for nested continuations on following lines
        // (parseNestedContinuationsForLevel expects self.current to point at potential nested lines)
        self.current += 1;

        const multi_line_continuations = try self.parseNestedContinuationsForLevel(indent);

        // If we have inline chained continuations (from |> step1 |> step2 |> step3),
        // attach multi-line continuations to the DEEPEST continuation in the chain
        try attachToDeepestChainTail(self.allocator, &cont, multi_line_continuations);

        return cont;
    }

    fn parsePipelineContinuationBase(self: *Parser, content: []const u8, indent: usize, location: errors.SourceLocation, link_lines: []const usize) !ast.Continuation {
        // This is a |> continuation (pipeline step on new line)

        // FIRST: Check if this is a Source block invocation (event with Source parameter)
        // Source blocks need special handling - they capture raw text, not collapsed content
        const has_open_brace = std.mem.indexOf(u8, content, "{") != null;
        const has_close_brace = std.mem.indexOf(u8, content, "}") != null;
        log_debug("[DEBUG] parsePipelineContinuationBase: content='{s}' has_open={} has_close={}\n", .{ content, has_open_brace, has_close_brace });

        const file_marker = findFileSourceMarker(content);
        if (file_marker) |marker| {
            if (marker.typed) {
                return self.fail(.PARSE005, location.line - 1, 0, "a typed file source `<type>\"path\"` was removed — declare the tag on the parameter (`source: Source[kind]`) and invoke with `@\"path\"`", .{});
            }
            // File-source step: the terminal carries a file closure `@"path"` —
            // the file twin of the `… {` source block handled below.
            // The step may itself contain further `|>` steps (`info(): i |> … |>
            // fmt.blk <file>"t.txt"`), which parseEventInvocation resolves; the file
            // source attaches to the terminal, and a `: bind`/`|>` tail after the
            // closing quote is its block-close twin (`}: f |> …`).
            const path_start = marker.marker_idx + 2;
            const path_rel_end = std.mem.indexOf(u8, content[path_start..], "\"") orelse {
                return self.fail(.PARSE005, location.line - 1, 0, "File source syntax requires a closing quote", .{});
            };
            const path_end = path_start + path_rel_end;
            const file_path = content[path_start..path_end];

            const front = self.splitFileSource(content, marker.marker_idx);
            const back = try self.extractFileBindTail(lexer.trim(content[path_end + 1 ..]), location);
            const temp_invocation = try self.parseEventInvocation(front);
            const path_str = try self.pathToString(temp_invocation.path);
            defer self.allocator.free(path_str);

            const file_content = self.readSourceFile(file_path) catch |err| {
                return self.fail(.PARSE005, location.line - 1, 0, "Failed to read source file '{s}': {s}", .{ file_path, @errorName(err) });
            };

            var final_invocation: ast.Invocation = undefined;
            if (self.registry.getEventType(path_str)) |event_type| {
                final_invocation = try self.createImplicitSourceInvocation(temp_invocation, file_content, null, event_type);
            } else {
                final_invocation = try self.createImplicitSourceInvocationDefault(temp_invocation, file_content, null);
            }
            if (back.bind) |rb| final_invocation.return_binding = rb;
            self.allocator.free(file_content);

            var continuations_: []ast.Continuation = undefined;
            if (std.mem.indexOf(u8, back.rest, "|>") != null) {
                continuations_ = try self.parseInlineContinuation(back.rest, indent, location.line - 1);
            } else {
                continuations_ = try self.parseContinuations(indent);
            }

            const step_ = ast.Step{ .invocation = final_invocation };
            return ast.Continuation{
                .branch = try self.allocator.dupe(u8, ""),
                .binding = null,
                .condition = null,
                .condition_expr = null,
                .node = step_,
                .indent = indent,
                .continuations = continuations_,
                .location = self.chainLinkLocation(location, link_lines, 0),
            };
        }

        if (has_open_brace and !has_close_brace) {
            const brace_idx = std.mem.lastIndexOf(u8, content, "{") orelse unreachable;
            const invocation_str = lexer.trim(content[0..brace_idx]);

            // Parse the invocation to get the event path
            const temp_invocation = try self.parseEventInvocation(invocation_str);
            const path_str = try self.pathToString(temp_invocation.path);
            defer self.allocator.free(path_str);

            // Check if this event has a Source parameter. An event NOT in the
            // registry yet (comptime keyword like fmt.blk, unresolved import)
            // optimistically takes the Source path — the same assumption the
            // root-site path makes — so a chain-step source block parses here
            // instead of the generic brace-collection path (which cannot see
            // the `}: name |> …` close bind).
            var has_source_param = false;
            var unresolved = false;
            if (self.registry.getEventType(path_str)) |event_type| {
                if (event_type.input_shape) |shape| {
                    for (shape.fields) |field| {
                        if (field.is_source) {
                            has_source_param = true;
                            break;
                        }
                    }
                }
            } else {
                unresolved = true;
            }

            if (has_source_param or unresolved) {
                // This IS a Source block - parse it properly!
                log_debug("[DEBUG] parsePipelineContinuationBase: has_source_param=true, path={s}\n", .{path_str});
                const result = try self.parseImplicitSourceBlock(indent, null, true);
                log_debug("[DEBUG] parseImplicitSourceBlock returned source len={d}\n", .{result.source.len});

                // Create the invocation with source_value
                var final_invocation: ast.Invocation = undefined;
                if (self.registry.getEventType(path_str)) |event_type| {
                    final_invocation = try self.createImplicitSourceInvocation(temp_invocation, result.source, result.phantom_type, event_type);
                } else {
                    final_invocation = try self.createImplicitSourceInvocationDefault(temp_invocation, result.source, result.phantom_type);
                }
                // `: name` bound on the block close (`fmt.blk { … }: f |> …`),
                // same rule as the root path — without this the emitter never
                // sees the name and the first `{{ f:s }}` is undeclared.
                if (result.bind_name) |rb| {
                    final_invocation.return_binding = rb;
                }
                self.allocator.free(result.source);

                // Create the step and continuation
                const step = ast.Step{ .invocation = final_invocation };

                return ast.Continuation{
                    .branch = try self.allocator.dupe(u8, ""),
                    .binding = null,
                    .condition = null,
                    .condition_expr = null,
                    .node = step,
                    .indent = indent,
                    .continuations = result.continuations,
                    .location = self.chainLinkLocation(location, link_lines, 0),
                };
            }
        }

        // Not a Source block - use regular multi-line branch constructor handling
        var full_content = content;
        var allocated_content: ?[]u8 = null;
        defer if (allocated_content) |ac| self.allocator.free(ac);

        // Multi-line invocation args on a line-start `|>` step: the branch path
        // joins unbalanced parens (210_122 quote-aware); a join step after a
        // nested arm never reaches that path, so it needs the same joiner here
        // (210_324).
        if (netParens(full_content) > 0) {
            var content_buf = try std.ArrayList(u8).initCapacity(self.allocator, 256);
            defer content_buf.deinit(self.allocator);
            try content_buf.appendSlice(self.allocator, full_content);

            var paren_depth: i32 = netParens(full_content);
            while (self.current < self.lines.len and paren_depth > 0) {
                const next_line = self.lines[self.current];
                const next_trimmed = lexer.trim(next_line);

                if (next_trimmed.len == 0) {
                    self.current += 1;
                    continue;
                }

                paren_depth += netParens(next_trimmed);
                try content_buf.appendSlice(self.allocator, " ");
                try content_buf.appendSlice(self.allocator, next_trimmed);
                self.current += 1;
            }

            if (allocated_content) |ac| self.allocator.free(ac);
            allocated_content = try content_buf.toOwnedSlice(self.allocator);
            full_content = allocated_content.?;
        }

        // Check if this might be starting a multi-line branch constructor
        if (std.mem.indexOf(u8, content, "{") != null and std.mem.indexOf(u8, content, "}") == null) {
            // We have an opening brace but no closing brace - look for it on subsequent lines
            var content_buf = try std.ArrayList(u8).initCapacity(self.allocator, 256);
            defer content_buf.deinit(self.allocator);
            try content_buf.appendSlice(self.allocator, content);

            // Track brace depth to handle nested objects (skip braces in strings/comments)
            var brace_depth: i32 = lexer.countBraceDepthChange(content);

            // Keep reading lines until all braces are matched
            while (self.current < self.lines.len and brace_depth > 0) {
                const next_line = self.lines[self.current];
                const next_indent = lexer.getIndent(next_line);

                // Stop if we hit a line with less indentation (unless it's just closing braces)
                const next_trimmed = lexer.trim(next_line);
                if (next_indent <= indent) {
                    // Check if it's only closing braces
                    var only_closing_braces = true;
                    for (next_trimmed) |c| {
                        if (c != '}' and c != ' ' and c != '\t') {
                            only_closing_braces = false;
                            break;
                        }
                    }
                    if (!only_closing_braces) {
                        // A line STARTING with `}` is the block's close, even
                        // with a bind+continuation tail (`}: f |> next()` /
                        // `}: f -> { … }`); sibling continuations never start
                        // with `}`. Without this the close line is dropped, the
                        // collected content never balances, and the `: name`
                        // bind is silently lost (fmt.blk chain steps).
                        if (!std.mem.startsWith(u8, next_trimmed, "}")) break;
                    }
                }

                // Add this line to our content
                try content_buf.appendSlice(self.allocator, " ");
                try content_buf.appendSlice(self.allocator, next_trimmed);
                self.current += 1;

                // Update brace depth (skip braces in strings/comments)
                brace_depth += lexer.countBraceDepthChange(next_trimmed);
            }

            allocated_content = try content_buf.toOwnedSlice(self.allocator);
            full_content = allocated_content.?;
        }

        // If content is empty, look for body on subsequent indented lines
        if (lexer.trim(full_content).len == 0) {
            // Skip comment lines and find the first real content line
            while (self.current < self.lines.len) {
                const next_line = self.lines[self.current];
                const next_indent = lexer.getIndent(next_line);

                // Must be more indented than the |> line
                if (next_indent <= indent) break;

                // Skip comment lines
                if (lexer.isCommentLine(next_line)) {
                    self.current += 1;
                    continue;
                }

                // Skip blank lines
                if (lexer.trim(next_line).len == 0) {
                    self.current += 1;
                    continue;
                }

                // Found the body line - check if it's a continuation or an invocation
                if (lexer.isContinuationLine(next_line)) {
                    // It's a continuation - let the caller handle nested continuations
                    break;
                }

                // It's an invocation line - parse it as the body
                const body_content = lexer.trim(next_line);
                self.current += 1;
                // Every step below is written on THIS body line — not on the
                // `|>` line `location` names — so the site stamps point here.
                const body_line_idx = self.current - 1;

                // Parse the invocation
                // Line-start `|>` continuation (KORU010 territory) — not a branch body.
                const body_steps = try self.parsePipelineSteps(body_content, false, location);
                const body_step: ?ast.Step = if (body_steps.len > 0) body_steps[0] else null;

                // Parse continuations of this invocation (at greater indentation than the |> line)
                // Use `indent` (the |> line's indent), not `next_indent` (the body's indent)
                // This matches the behavior of inline |> where continuations are relative to the |> line
                var body_continuations: []const ast.Continuation = try self.parseNestedContinuationsForLevel(indent);

                // If there are chained steps, build the chain
                if (body_steps.len > 1) {
                    var current_nested: []const ast.Continuation = body_continuations;

                    var step_idx: usize = body_steps.len;
                    while (step_idx > 1) {
                        step_idx -= 1;

                        var cont_list = try std.ArrayList(ast.Continuation).initCapacity(self.allocator, 1);
                        try cont_list.append(self.allocator, ast.Continuation{
                            .branch = try self.allocator.dupe(u8, ""),
                            .binding = null,
                            .binding_annotations = &[_][]const u8{},
                            .binding_type = .branch_payload,
                            .condition = null,
                            .condition_expr = null,
                            .node = body_steps[step_idx],
                            .indent = next_indent,
                            .continuations = current_nested,
                            .location = self.getLineLocation(body_line_idx, next_indent),
                        });

                        current_nested = try cont_list.toOwnedSlice(self.allocator);
                    }
                    body_continuations = current_nested;
                }

                return ast.Continuation{
                    .branch = try self.allocator.dupe(u8, ""),
                    .binding = null,
                    .condition = null,
                    .condition_expr = null,
                    .node = body_step,
                    .indent = indent,
                    .continuations = body_continuations,
                    .location = self.getLineLocation(body_line_idx, next_indent),
                };
            }

            return self.fail(
                .PARSE001,
                self.current,
                indent + 1,
                "Pipeline continuation '|>' requires a step. Nested flows (~) are not allowed here.",
                .{},
            );
        }

        // Line-start `|>` continuation (KORU010 territory) — not a branch body.

        // A trailing top-level `-> produce` on the last `|>` step of a branch
        // arm's chain (`|> f(x): v -> expr`) is the bare-return produce arm —
        // the same chain-tail grammar parseBranchContinuationBase strips for
        // `| done |> … -> expr` and parseInlineContinuation strips for flow-level
        // chains (020_030). `->` is not a `|>` delimiter, so it rides on the
        // final segment; without this strip the invocation parser's arg scan
        // silently swallows it (return_binding kept, produce dropped, false
        // KORU100 on the binding).
        var produce_tail: ?[]const u8 = null;
        {
            const fc_nc = stripTrailingLineComment(full_content);
            if (indexOfTopLevelArrow(fc_nc)) |aidx| {
                const pt = lexer.trim(fc_nc[aidx + 2 ..]);
                if (pt.len > 0) {
                    produce_tail = pt;
                    full_content = lexer.trim(fc_nc[0..aidx]);
                }
            }
        }

        const steps = try self.parsePipelineSteps(full_content, false, location);
        const step: ?ast.Step = if (steps.len > 0) steps[0] else null;

        // The stripped produce becomes the innermost continuation of the chain:
        // a bare-return branch_constructor (the same node the subflow-head
        // `head(): v -> expr` produce uses).
        const produce_conts: []const ast.Continuation = if (produce_tail) |pt| blk: {
            const conts = try self.allocator.alloc(ast.Continuation, 1);
            conts[0] = try self.bareReturnContinuation(pt, indent, self.chainLinkLocation(location, link_lines, if (steps.len > 0) steps.len - 1 else 0), &.{});
            break :blk conts;
        } else &[_]ast.Continuation{};

        // FIX: Chain additional steps as nested continuations (same as parseBranchContinuationBase)
        if (steps.len > 1) {
            // Build chain from back to front — produce rides the last step.
            const current_nested: []const ast.Continuation = try self.chainTrailingSteps(steps, produce_conts, indent, location, link_lines);

            return ast.Continuation{
                .branch = try self.allocator.dupe(u8, ""), // Empty branch for pipeline continuation
                .binding = null,
                .condition = null,
                .condition_expr = null,
                .node = step,
                .indent = indent,
                .continuations = current_nested, // Points to steps[1] -> steps[2] -> ...
                .location = self.chainLinkLocation(location, link_lines, 0),
            };
        }

        return ast.Continuation{
            .branch = try self.allocator.dupe(u8, ""), // Empty branch for pipeline continuation
            .binding = null,
            .condition = null,
            .condition_expr = null,
            .node = step,
            .indent = indent,
            .continuations = produce_conts, // Will be filled by caller when empty
            .location = self.chainLinkLocation(location, link_lines, 0),
        };
    }

    fn parsePipelineSteps(
        self: *Parser,
        content: []const u8,
        allow_terminal_body: bool,
        location: errors.SourceLocation,
    ) ![]ast.Step {
        var steps = try std.ArrayList(ast.Step).initCapacity(self.allocator, 8);
        errdefer {
            for (steps.items) |*step| {
                step.deinit(self.allocator);
            }
            steps.deinit(self.allocator);
        }

        // Check if there's a @label at the end (without |>)
        var working_content = content;
        var trailing_label: ?[]const u8 = null;
        if (lexer.extractLabel(content)) |label| {
            trailing_label = try self.allocator.dupe(u8, label);
            working_content = lexer.withoutLabel(content);
        }

        // Split on `|>` AND `=>` at brace/paren/bracket depth 0 (outside strings
        // and line comments), tagging each segment with the delimiter that
        // preceded it: `=>` → construction, `|>`/first → ordinary step. The
        // delimiter is authoritative; parseStepKind never guesses from content.
        {
            var seg_start: usize = 0;
            var seg_is_ctor = false; // first segment is never `=>`-introduced
            var depth: i32 = 0;
            var in_str = false;
            const scan_end: usize = working_content.len;
            var k: usize = 0;
            while (k < working_content.len) {
                const c = working_content[k];
                if (in_str) {
                    if (c == '"' and (k == 0 or working_content[k - 1] != '\\')) in_str = false;
                    k += 1;
                    continue;
                }
                if (c == '"') {
                    in_str = true;
                    k += 1;
                    continue;
                }
                if (c == '/' and k + 1 < working_content.len and working_content[k + 1] == '/') {
                    // Line comment: skip to ITS line end, not end of text. A
                    // comment interior to a multi-line source block would
                    // otherwise amputate the block's closing `}` (390_119).
                    // Bypassing the comment text also keeps `{`/`}` inside it
                    // out of the depth counter.
                    while (k < working_content.len and working_content[k] != '\n') k += 1;
                    continue;
                }
                if (c == '{' or c == '(' or c == '[') {
                    depth += 1;
                    k += 1;
                    continue;
                }
                if (c == '}' or c == ')' or c == ']') {
                    depth -= 1;
                    k += 1;
                    continue;
                }
                if (depth == 0 and k + 1 < working_content.len) {
                    const arrow = working_content[k + 1] == '>';
                    if (arrow and (c == '|' or c == '=')) {
                        const seg = lexer.trim(working_content[seg_start..k]);
                        if (seg.len > 0) {
                            try steps.append(self.allocator, try self.parseStepKind(seg, seg_is_ctor));
                        }
                        seg_is_ctor = (c == '=');
                        k += 2;
                        seg_start = k;
                        continue;
                    }
                }
                k += 1;
            }
            const last = lexer.trim(working_content[seg_start..scan_end]);
            const last_nc = if (last.len > 0)
                lexer.trim(try lexer.stripLineComments(self.allocator, last))
            else
                last;
            if (last_nc.len > 0) {
                try steps.append(self.allocator, try self.parseStepKind(last, seg_is_ctor));
            } else if (seg_start > 0) {
                // The content ends on a `|>`/`=>` delimiter — a dangling
                // operator, refused everywhere it can be written (210_238;
                // branch position enforces the same shape at 210_066).
                const op: []const u8 = if (seg_is_ctor) "=>" else "|>";
                try self.reporter.addErrorWithHintAndSpan(
                    .PARSE001,
                    location.line,
                    location.column,
                    2,
                    "Step must follow '{s}' on the same line",
                    .{op},
                    "Put the step inline after `{s}`, or lead the next line with `|>` — a trailing `{s}` does not continue the chain.",
                    .{ op, op },
                );
                return error.ParseError;
            }
        }

        // Add trailing label if present
        if (trailing_label) |label| {
            try steps.append(self.allocator, ast.Step{ .label_apply = label });
        }

        // `_` (terminal) is legal ONLY as the sole step of a branch handler body.
        // - At index > 0 or with siblings: meaningless chain (`~A() |> _`,
        //   `| ok |> doX() |> _`, split-pipeline tails like 2104_12).
        // - In non-branch-body context: meaningless even alone — void chains
        //   produce no value to discard.
        for (steps.items, 0..) |step, i| {
            if (step != .terminal) continue;
            if (i > 0 or steps.items.len > 1) {
                try self.reporter.addErrorWithHintAndSpan(
                    .KORU010,
                    location.line,
                    location.column,
                    1,
                    "'_' is only legal as the sole body of a branch handler",
                    .{},
                    "'_' has meaning only as `| branch [binding] |> _`. Chaining `|> _` after another step is meaningless — drop the `|> _`.",
                    .{},
                );
                return error.ParseError;
            }
            if (!allow_terminal_body) {
                try self.reporter.addErrorWithHintAndSpan(
                    .KORU010,
                    location.line,
                    location.column,
                    1,
                    "'_' is only legal as the body of a branch handler",
                    .{},
                    "'_' has meaning only as `| branch [binding] |> _`. Outside a branch handler body — top-level void chain, split-pipeline tail — `|> _` is meaningless.",
                    .{},
                );
                return error.ParseError;
            }
        }

        return steps.toOwnedSlice(self.allocator);
    }

    fn parseStep(self: *Parser, content: []const u8) anyerror!ast.Step {
        // Default: a `|>`-introduced (or first/void) step — never a construction.
        return self.parseStepKind(content, false);
    }

    /// Parse one pipeline step. `force_ctor` is set by the splitter when the
    /// step was introduced by `=>` (the construct glyph). Construction-vs-
    /// invocation is decided by the DELIMITER, never guessed from content —
    /// that is the whole point of the `=>` design.
    fn parseStepKind(self: *Parser, content: []const u8, force_ctor: bool) anyerror!ast.Step {
        // Strip line comments. String-aware: a step carries invocation
        // arguments, and an argument carries string literals — a URL truncated
        // at its scheme separator reports as unbalanced parentheses (210_171).
        // Per-line, not to-end-of-text: a step carrying a multi-line source
        // block keeps its interior `//` comments as block content, and cutting
        // at the first one drops the closing `}` (390_119).
        const clean_content = try lexer.stripLineComments(self.allocator, content);

        // In-flow compiler annotations: a chain step may carry a leading `[...]`
        // annotation (e.g. `[with]std/parser:grammar(...)`), exactly as a flow
        // head can. `looksLikeInvocation` requires an identifier start, so a
        // leading `[` never begins a valid bare step otherwise — there is no
        // ambiguity to resolve. Peel every leading annotation group (reusing the
        // flow-head `parseAnnotationBlock` path), classify the remainder as the
        // step, and hang the annotations on its invocation.
        {
            var rest = lexer.trim(clean_content);
            if (rest.len > 0 and rest[0] == '[') {
                var anns = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
                errdefer {
                    for (anns.items) |a| self.allocator.free(a);
                    anns.deinit(self.allocator);
                }
                while (rest.len > 0 and rest[0] == '[') {
                    const block = try self.parseAnnotationBlock(rest, self.current);
                    for (block.annotations) |a| try anns.append(self.allocator, a);
                    self.allocator.free(block.annotations); // strings moved into `anns`; free the slice
                    // Step annotations are inline by construction, so this is
                    // empty in practice; freed rather than assumed.
                    if (block.prose.len > 0) self.allocator.free(block.prose);
                    rest = lexer.trim(block.remaining);
                }
                var inner = try self.parseStepKind(rest, force_ctor);
                const owned = try anns.toOwnedSlice(self.allocator);
                switch (inner) {
                    .invocation => |*inv| inv.annotations = owned,
                    .label_with_invocation => |*lwi| lwi.invocation.annotations = owned,
                    else => {
                        // Only invocations carry step annotations. Freeing them
                        // here swallows text the author wrote — refuse instead.
                        const err = self.fail(
                            .PARSE003,
                            self.current + 1,
                            1,
                            "annotation '[{s}]' has nothing to attach to — a step annotation only applies to an invocation",
                            .{owned[0]},
                        );
                        for (owned) |a| self.allocator.free(a);
                        self.allocator.free(owned);
                        return err;
                    },
                }
                return inner;
            }
        }

        // Check for terminal marker (_)
        if (std.mem.eql(u8, lexer.trim(clean_content), "_")) {
            return ast.Step{ .terminal = {} };
        }

        // Check for label anchor declaration (#name event(...))
        if (lexer.startsWith(clean_content, "#")) {
            const after_hash = lexer.trim(clean_content[1..]);

            // Check if there's an event invocation after the label
            // Pattern: #label event(args) or #label event.path(args)
            const space_idx = std.mem.indexOfScalar(u8, after_hash, ' ');
            if (space_idx) |idx| {
                // We have something after the label - check if it looks like an invocation
                const potential_label = after_hash[0..idx];
                const after_space = lexer.trim(after_hash[idx + 1 ..]);

                // Check if what follows looks like an event invocation
                if (std.mem.indexOfScalar(u8, after_space, '(') != null or
                    std.mem.indexOfScalar(u8, after_space, '.') != null)
                {
                    // This is a label declaration pattern: #label event(args)
                    // Parse the invocation part
                    const inv_step = try self.parseStep(after_space);
                    if (inv_step == .invocation) {
                        return ast.Step{
                            .label_with_invocation = .{
                                .label = try self.allocator.dupe(u8, potential_label),
                                .invocation = inv_step.invocation,
                                .is_declaration = true, // # means declaration/anchor
                            },
                        };
                    }
                }
            }

            // If we get here, it's malformed - for now, parse as invocation
            // TODO: Better error handling
            return try self.parseStep(after_hash);
        }

        // Check for label jump (@label(args))
        if (lexer.startsWith(clean_content, "@")) {
            const after_at = lexer.trim(clean_content[1..]);

            // Check if there's a paren (args) after the label: @label(args)
            const paren_idx = std.mem.indexOfScalar(u8, after_at, '(');
            if (paren_idx) |p_idx| {
                // Extract label name (everything before the paren)
                const label_name = lexer.trim(after_at[0..p_idx]);

                // Find the matching closing parenthesis
                var args_end = p_idx + 1;
                _ = lexer.scanToCloser(after_at, &args_end, '(', ')');

                // Parse the arguments
                const args_str = after_at[p_idx..args_end];
                const parsed_args = try self.parseArgsReported(args_str);
                defer self.allocator.free(parsed_args);

                try self.checkRedundantPunning(parsed_args, self.current);

                // Transfer ownership to AST
                var arg_list = try std.ArrayList(ast.Arg).initCapacity(self.allocator, parsed_args.len);
                defer arg_list.deinit(self.allocator);
                for (parsed_args) |arg| {
                    var ast_arg = ast.Arg{
                        .name = arg.name,
                        .value = arg.value,
                        .phantom_type = arg.phantom_type,
                        .had_explicit_label = arg.had_explicit_label,
                    };
                    tryParseArgExpression(self.allocator, &ast_arg);
                    try arg_list.append(self.allocator, ast_arg);
                }

                return ast.Step{ .label_jump = .{
                    .label = try self.allocator.dupe(u8, label_name),
                    .args = try arg_list.toOwnedSlice(self.allocator),
                } };
            }

            // Simple label apply without args (for compatibility)
            return ast.Step{ .label_apply = try self.allocator.dupe(u8, after_at) };
        }

        // Check for nested flow invocation (~event) - NOT ALLOWED in pipeline steps
        // Flows (~) can only appear at the top level, not nested inside continuations
        if (lexer.startsWith(clean_content, "~")) {
            return self.fail(
                .PARSE001,
                self.current,
                0,
                "Nested flows (~) are not allowed inside continuations. Use a bare tor call instead: remove the ~ prefix.",
                .{},
            );
        }

        // `=>`-introduced step: a branch construction. The delimiter is
        // authoritative — we do NOT guess from content (no `is_regular_bc`,
        // no newline-sensitivity). Layout is irrelevant.
        if (force_ctor) {
            return try self.parseConstructionStep(clean_content);
        }

        // `|>`-introduced (or first/void) step: invocation or Zig expression,
        // NEVER a branch constructor. A construction here requires `=>`.
        if (looksLikeInvocation(clean_content)) {
            return ast.Step{ .invocation = try self.parseEventInvocation(clean_content) };
        }

        // Glyph discipline (KORU103): `|>` CHAINS a step — an invocation or a `_`
        // discard — it never introduces a bare VALUE. A value (literal, arithmetic,
        // bare identifier, …) is PRODUCED with `->`. This kills the old
        // `! v p |> p.acc + 1` resume spelling in favour of `! v p -> p.acc + 1`.
        //
        // Point-free chain (option A): a bare identifier-PATH after `|>`
        // (`stage-b`, `std/io:print`) is a PROVISIONAL invocation whose args
        // thread in — accept it here; the desugar resolves it to an event and
        // errors if it isn't one. A value/expression (spaces, operators, a
        // leading digit, literals) still falls through to KORU103 below.
        bare_ident: {
            const bare = lexer.trim(clean_content);
            if (bare.len == 0) break :bare_ident;
            if (!(std.ascii.isAlphabetic(bare[0]) or bare[0] == '_')) break :bare_ident;
            for (bare) |c| {
                if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.' or c == ':' or c == '/') continue;
                break :bare_ident;
            }
            return ast.Step{ .invocation = try self.parseEventInvocation(clean_content) };
        }

        if (!std.mem.eql(u8, clean_content, "_")) {
            return self.fail(
                .KORU103,
                self.current,
                0,
                "`|>` chains a step; it cannot introduce the value `{s}` — produce a value with `->` (e.g. `-> {s}`)",
                .{ clean_content, clean_content },
            );
        }

        // Anything else at body position is a Zig expression node: string
        // literal, numeric literal, anonymous struct literal, arithmetic
        // expression, effect-branch resume value, etc.
        return ast.Step{ .expression = try self.allocator.dupe(u8, clean_content) };
    }

    /// Parse the content after `=>` into a branch-constructor step. Handles the
    /// brace form (`name { ... }`, `.{ ... }`) and the braceless identity form
    /// (`name`, `name value`). No content heuristics — the `=>` already told us
    /// this is a construction.
    fn parseConstructionStep(self: *Parser, clean_content: []const u8) !ast.Step {
        if (std.mem.indexOf(u8, clean_content, "{") != null) {
            return ast.Step{ .branch_constructor = try self.parseBranchConstructorWithContext(clean_content) };
        }
        const trimmed_content = lexer.trim(clean_content);
        const first_space = std.mem.indexOfAny(u8, trimmed_content, &[_]u8{ ' ', '\t' });
        const candidate_name = if (first_space) |idx| lexer.trim(trimmed_content[0..idx]) else trimmed_content;
        const expr_part = if (first_space) |idx| lexer.trim(trimmed_content[idx..]) else "";
        // A construction must NAME a branch. A call-shaped RHS (`=> void-sink()`,
        // `=> print.ln(f)`) has no name — the parens used to ride along as a
        // "payloadless constructor named 'void-sink()'" and the emitter produced
        // garbage. Refuse exactly that: a paren-bearing name. NOT all
        // non-identifier names — a value-shaped RHS (`=> 42` on an effect
        // resume) must reach the glyph-discipline check (KORU102, 400_122)
        // rather than die here as a misnamed constructor.
        if (std.mem.indexOfAny(u8, candidate_name, &[_]u8{ '(', ')' }) != null) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "invalid branch constructor name '{s}' — must be a single identifier",
                .{candidate_name},
            );
        }
        // `=> err _` — a discard is not a value; a branch cannot be constructed
        // from it (the emitted `_` dies in Zig, not in Koru).
        if (std.mem.eql(u8, expr_part, "_")) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "cannot construct a branch from a discard — '_' is not a value",
                .{},
            );
        }
        return ast.Step{ .branch_constructor = .{
            .branch_name = try self.allocator.dupe(u8, candidate_name),
            .fields = &.{},
            .plain_value = if (expr_part.len > 0) try self.allocator.dupe(u8, expr_part) else null,
            .has_expressions = expr_part.len > 0,
        } };
    }

    /// Returns true iff `content` starts with an identifier path followed
    /// by `(` (function-style invocation) or `{` (Source-block invocation).
    /// Used to discriminate invocation-shaped steps from expression steps
    /// at body position.
    fn looksLikeInvocation(content: []const u8) bool {
        var i: usize = 0;
        // Skip leading whitespace
        while (i < content.len and (content[i] == ' ' or content[i] == '\t')) : (i += 1) {}
        if (i >= content.len) return false;
        // First char must start an identifier path (letter or underscore)
        if (!(std.ascii.isAlphabetic(content[i]) or content[i] == '_')) return false;
        // Consume identifier path: IDENT(.IDENT)*(:IDENT(.IDENT)*)?
        // Also accept `[` `]` for Source-block type hints inside the path.
        while (i < content.len) : (i += 1) {
            const c = content[i];
            if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.' or c == ':' or c == '/' or c == '[' or c == ']') continue;
            break;
        }
        // Optional `|variant` suffix (e.g. `std/kernel:self|mlir { ... }`).
        // The `|` must be immediately followed by an identifier start, so this
        // can never swallow a `|>` chain glyph (its next char is `>`).
        if (i + 1 < content.len and content[i] == '|' and
            (std.ascii.isAlphabetic(content[i + 1]) or content[i + 1] == '_'))
        {
            i += 1;
            while (i < content.len) : (i += 1) {
                const c = content[i];
                if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '[' or c == ']') continue;
                break;
            }
        }
        // After the path, skip whitespace
        while (i < content.len and (content[i] == ' ' or content[i] == '\t')) : (i += 1) {}
        if (i >= content.len) return false;
        // Invocation if next char is `(` (function-style) or `{` (Source-block).
        return content[i] == '(' or content[i] == '{';
    }

    fn splitFieldsRespectingBraces(self: *Parser, fields_str: []const u8) ![][]const u8 {
        var result = try std.ArrayList([]const u8).initCapacity(self.allocator, 8);
        defer result.deinit(self.allocator);

        var brace_depth: i32 = 0;
        var bracket_depth: i32 = 0;
        var paren_depth: i32 = 0;
        var in_string = false;
        var field_start: usize = 0;

        var i: usize = 0;
        while (i < fields_str.len) : (i += 1) {
            const c = fields_str[i];

            // Handle string literals
            if (c == '"' and (i == 0 or fields_str[i - 1] != '\\')) {
                in_string = !in_string;
                continue;
            }

            if (in_string) continue;

            // Track brace, bracket, and paren depth
            if (c == '{') brace_depth += 1;
            if (c == '}') brace_depth -= 1;
            if (c == '[') bracket_depth += 1;
            if (c == ']') bracket_depth -= 1;
            if (c == '(') paren_depth += 1;
            if (c == ')') paren_depth -= 1;

            // Split on comma only at top level (outside all nested structures)
            if (c == ',' and brace_depth == 0 and bracket_depth == 0 and paren_depth == 0) {
                const field = lexer.trim(fields_str[field_start..i]);
                if (field.len > 0) {
                    try result.append(self.allocator, field);
                }
                field_start = i + 1;
            }
        }

        // Don't forget the last field
        const last_field = lexer.trim(fields_str[field_start..]);
        if (last_field.len > 0) {
            try result.append(self.allocator, last_field);
        }

        return try result.toOwnedSlice(self.allocator);
    }

    fn parseBranchConstructor(self: *Parser, content: []const u8) !ast.BranchConstructor {
        return self.parseBranchConstructorWithContext(content, self.isInProc());
    }

    /// Parse a branch-construct string in either form: braced `ok { f: v }`
    /// (delegates to parseBranchConstructorWithContext) or braceless `ok v` /
    /// `ok` (identity construct). Used for a same-line `=> construct` after a
    /// bare-return head bind (`~run = head(): v => ok v`).
    fn parseConstructString(self: *Parser, s: []const u8) !ast.BranchConstructor {
        if (std.mem.indexOfScalar(u8, s, '{') != null) {
            return self.parseBranchConstructorWithContext(s);
        }
        const sp = std.mem.indexOfAny(u8, s, &[_]u8{ ' ', '\t' });
        const branch_name = if (sp) |idx| lexer.trim(s[0..idx]) else s;
        const plain = if (sp) |idx| lexer.trim(s[idx..]) else "";
        // The braceless `=> construct` path never validated its name — a
        // call-shaped RHS (`=> void-sink()`, `=> print.ln(f)`) rode along as
        // a "payloadless constructor named 'void-sink()'" and the emitter
        // produced garbage. Refuse exactly the paren-bearing name; a
        // value-shaped RHS must reach its own downstream check (KORU102).
        if (std.mem.indexOfAny(u8, branch_name, &[_]u8{ '(', ')' }) != null) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "invalid branch constructor name '{s}' — must be a single identifier",
                .{branch_name},
            );
        }
        // `=> err _` — a discard is not a value; a branch cannot be
        // constructed from it (the emitted `_` dies in Zig, not in Koru).
        if (std.mem.eql(u8, plain, "_")) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "cannot construct a branch from a discard — '_' is not a value",
                .{},
            );
        }
        return ast.BranchConstructor{
            .branch_name = try self.allocator.dupe(u8, branch_name),
            .fields = &.{},
            .plain_value = if (plain.len > 0) try self.allocator.dupe(u8, plain) else null,
            .has_expressions = plain.len > 0,
        };
    }

    /// Append lines to `content` until the open brace depth at `brace_depth`
    /// closes; braces inside strings/comments don't count toward the depth.
    fn collectBracedLines(
        self: *Parser,
        content: *std.ArrayList(u8),
        brace_depth: *i32,
        layout: enum { constructor, source },
    ) !void {
        while (self.current < self.lines.len and brace_depth.* > 0) {
            const curr_line = self.lines[self.current];
            self.current += 1;

            const trimmed_line = lexer.trim(curr_line);
            if (layout == .source) {
                try content.append(self.allocator, '\n');
            } else if (trimmed_line.len == 0) continue;

            brace_depth.* += lexer.countBraceDepthChange(trimmed_line);
            try content.appendSlice(self.allocator, trimmed_line);
            if (layout == .constructor and brace_depth.* > 0) {
                try content.append(self.allocator, ' ');
            }
        }
    }

    /// Wrap one parsed constructor as an `.immediate_impl` item: annotations
    /// duped, location off the head line, `is_impl` from the qualified path.
    fn immediateImplItem(
        self: *Parser,
        event_path: ast.DottedPath,
        branch_constructor: ast.BranchConstructor,
        annotations: [][]const u8,
        head_line_idx: usize,
        line: []const u8,
    ) !ast.Item {
        return ast.Item{ .immediate_impl = .{
            .event_path = event_path,
            .value = branch_constructor,
            .annotations = try self.dupeAnnotations(annotations),
            .location = self.getLineLocation(head_line_idx, lexer.getIndent(line)),
            .module = try self.allocator.dupe(u8, self.module_name),
            .is_impl = event_path.module_qualifier != null,
        } };
    }

    fn parseBranchConstructorWithContext(self: *Parser, content: []const u8) !ast.BranchConstructor {
        // Format: branch_name { field: value, field: value }
        // OR shorthand: .{ .branch_name = .{ fields } }
        const brace_idx = std.mem.indexOf(u8, content, "{") orelse {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "expected '{{' in branch constructor",
                .{},
            );
        };

        // Find the closing brace first (needed for both regular and shorthand forms)
        const closing_idx = std.mem.lastIndexOf(u8, content, "}") orelse {
            return self.fail(
                .PARSE004,
                self.current,
                @intCast(brace_idx + 1),
                "unmatched '{{' in branch constructor",
                .{},
            );
        };

        var branch_name = lexer.trim(content[0..brace_idx]);
        var fields_content: []const u8 = content[brace_idx + 1 .. closing_idx];

        // Empty constructor braces are a relic: `=> done {}` and `=> done`
        // used to parse to DIFFERENT trees (the braces flipped
        // has_expressions), a two-spellings-one-meaning wart. Ruled illegal
        // 2026-07-02: a payloadless construct has exactly one spelling.
        if (!std.mem.eql(u8, branch_name, ".") and lexer.trim(fields_content).len == 0) {
            return self.failWithHint(
                .PARSE003,
                self.current,
                @intCast(brace_idx + 1),
                "empty constructor braces on '{s}' — a payloadless branch constructs with its name alone",
                .{branch_name},
                "drop the braces: write '=> {s}' instead of '=> {s} {{}}'",
                .{ branch_name, branch_name },
            );
        }

        // A regular `name { ... }` construction requires a valid single-identifier
        // branch name (`.` is the `.{ ... }` immediate shorthand, handled below).
        // Rejects malformed names like `invalid name { ... }` (space in name).
        if (!std.mem.eql(u8, branch_name, ".") and !isValidIdentifier(branch_name)) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "invalid branch constructor name '{s}' — must be a single identifier",
                .{branch_name},
            );
        }

        // Check for .{ shorthand (immediate return)
        // Format: .{ .branch_name = .{ fields } }
        if (std.mem.eql(u8, branch_name, ".")) {
            const inner_content = lexer.trim(content[brace_idx + 1 .. closing_idx]);
            // Format should be: .branch_name = .{ fields }
            // Extract branch_name from .branch_name
            if (lexer.startsWith(inner_content, ".")) {
                const after_dot = inner_content[1..];
                const eq_idx = std.mem.indexOf(u8, after_dot, "=");
                if (eq_idx) |idx| {
                    branch_name = lexer.trim(after_dot[0..idx]);
                    // Extract fields from the inner .{ fields } part
                    const after_eq = lexer.trim(after_dot[idx + 1 ..]);
                    // Find the inner .{ ... }
                    const inner_brace_idx = std.mem.indexOf(u8, after_eq, "{");
                    const inner_closing_idx = std.mem.lastIndexOf(u8, after_eq, "}");
                    if (inner_brace_idx != null and inner_closing_idx != null) {
                        fields_content = after_eq[inner_brace_idx.? + 1 .. inner_closing_idx.?];
                    } else {
                        return self.fail(
                            .PARSE003,
                            self.current,
                            0,
                            "invalid .{{ shorthand syntax - expected .{{ .branch_name = .{{ fields }} }}",
                            .{},
                        );
                    }
                } else {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        0,
                        "invalid .{{ shorthand syntax - expected .{{ .branch_name = ... }}",
                        .{},
                    );
                }
            } else {
                return self.fail(
                    .PARSE003,
                    self.current,
                    0,
                    "invalid .{{ shorthand syntax - expected .{{ .branch_name = ... }}",
                    .{},
                );
            }
        }

        // Validate branch name is a valid identifier
        if (!isValidIdentifier(branch_name)) {
            return self.fail(
                .PARSE003,
                self.current,
                0,
                "invalid branch name '{s}' in constructor - must be a valid identifier",
                .{branch_name},
            );
        }

        const fields_str = lexer.trim(fields_content);

        // Check if this is a plain value (identity branch) vs field punning
        // Plain value: no field separators AND no field access patterns
        // Field punning: contains '.' paths like w.value that should become { value: w.value }
        const is_plain_value = blk: {
            if (fields_str.len == 0) break :blk false;
            var depth: i32 = 0;
            var has_dot_at_depth_0 = false;
            var has_comma_at_depth_0 = false;
            var has_operator_at_depth_0 = false;
            for (fields_str) |c| {
                switch (c) {
                    '{', '(', '[' => depth += 1,
                    '}', ')', ']' => depth -= 1,
                    ':', '=' => if (depth == 0) break :blk false, // Explicit field syntax
                    '.' => if (depth == 0) {
                        has_dot_at_depth_0 = true;
                    },
                    ',' => if (depth == 0) {
                        has_comma_at_depth_0 = true;
                    },
                    '+', '-', '*', '/' => if (depth == 0) {
                        has_operator_at_depth_0 = true;
                    },
                    else => {},
                }
            }
            // If there's a dot but no operators, it's field punning, not plain value
            // e.g., { w.value } should be { value: w.value }, not identity
            // But { a + b } should be plain value (identity branch)
            if (has_dot_at_depth_0 and !has_operator_at_depth_0) break :blk false;
            // If there are commas, it's multiple fields with punning
            if (has_comma_at_depth_0) break :blk false;
            break :blk true;
        };

        if (is_plain_value) {
            // Plain value syntax: branch { expr } → return .{ .branch = expr }
            // Used for identity branches like: sum a + b
            return ast.BranchConstructor{
                .branch_name = try self.allocator.dupe(u8, branch_name),
                .fields = &.{},
                .plain_value = try self.allocator.dupe(u8, fields_str),
                .has_expressions = true,
            };
        }

        var fields = try std.ArrayList(ast.Field).initCapacity(self.allocator, 4);
        errdefer {
            for (fields.items) |*field| field.deinit(self.allocator);
            fields.deinit(self.allocator);
        }

        if (fields_str.len > 0) {
            // Parse fields: field: value, field: value
            // But be careful with nested objects that contain commas
            const fields_list = try self.splitFieldsRespectingBraces(fields_str);
            defer self.allocator.free(fields_list);

            for (fields_list) |field_str| {
                const trimmed = lexer.trim(field_str);
                // Support both : and = as field separators
                const colon_idx = std.mem.indexOf(u8, trimmed, ":");
                const eq_idx = std.mem.indexOf(u8, trimmed, "=");
                const sep_idx = if (colon_idx) |c_idx|
                    (if (eq_idx) |e_idx| @min(c_idx, e_idx) else c_idx)
                else
                    eq_idx;

                const field_name: []const u8 = if (sep_idx) |idx| blk: {
                    // Explicit form: name: value or .name = value
                    break :blk lexer.trim(trimmed[0..idx]);
                } else blk: {
                    // Shorthand form - check if it's a field access like b.value
                    const dot_idx = std.mem.lastIndexOf(u8, trimmed, ".");
                    if (dot_idx) |idx| {
                        // Take the field name after the dot
                        break :blk lexer.trim(trimmed[idx + 1 ..]);
                    } else {
                        // Simple identifier - use as is
                        break :blk trimmed;
                    }
                };

                // Reject Zig-style struct syntax: .{ .field = value }
                // Koru uses: branch_name { field: value }
                if (lexer.startsWith(field_name, ".")) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "Zig-style struct syntax '.{s}' is not valid Koru — use 'field_name: value' instead of '.field_name = value'",
                        .{field_name},
                    );
                }

                const field_value = if (sep_idx) |idx|
                    lexer.trim(trimmed[idx + 1 ..])
                else
                    trimmed; // The whole expression becomes the value

                // `: value` / `name:` — a dropped name or dropped value used
                // to append a half-empty field that reached emitted Zig as
                // `expected field initializer` / `expected expression, found '}'`.
                if (sep_idx != null and field_name.len == 0) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "field has no name — a field is `name: value` or a bare punnable name; `: value` dropped the name",
                        .{},
                    );
                }
                if (sep_idx != null and field_value.len == 0) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "field '{s}' has no value — a field is `name: value`; `{s}:` dropped the value",
                        .{ field_name, field_name },
                    );
                }

                // Missing comma between fields on one line: `{ a: 1 b: 2 }`
                // reads as one field `a` whose value is `1 b: 2`. The shared
                // boundary detector lives in struct_literal — a whitespace +
                // `ident:` at depth 0 inside a value is always a second field.
                if (struct_literal.fusedFieldLine(field_value)) |fused| {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "missing comma — '{s}' began a new field but was read as part of the field above it; separate fields with commas",
                        .{fused},
                    );
                }

                // Reject redundant explicit labels: `{ x: x }` and `{ x: p.x }`
                // both pun to `{ x }` / `{ p.x }`. Only fires when the user
                // wrote an explicit separator and punning would produce the
                // same field name — purely syntactic, no false positives.
                if (sep_idx != null) {
                    const punning_arg = lexer.ArgPair{
                        .name = field_name,
                        .value = field_value,
                        .had_explicit_label = true,
                    };
                    if (lexer.isRedundantExplicitLabel(punning_arg)) {
                        const site = self.redundantLabelSite(field_name, field_value);
                        return self.failWithHint(
                            .PARSE005,
                            site.line,
                            site.column,
                            "redundant explicit label '{s}:' — the value '{s}' already puns to '{s}'",
                            .{ field_name, field_value, field_name },
                            "drop the label: write '{s}' instead of '{s}: {s}'",
                            .{ field_value, field_name, field_value },
                        );
                    }
                }

                // Structural validation: reject function calls in branch constructors.
                // Branch constructors must be pure — no side effects, no function calls.
                // Builtins (@as, @intCast), arithmetic, array indexing, and conditionals
                // are allowed. If you need to compute a value, use event chaining.
                // (Shares the one expression-admission predicate with the KORU104
                // wall in flow_checker — never a second implementation.)
                if (expression_parser.textContainsCall(self.allocator, field_value)) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "branch constructor field '{s}' contains a function call — branch constructors must be pure. Use tor chaining instead.",
                        .{field_name},
                    );
                }

                // Always store expression string for code generation
                try fields.append(self.allocator, ast.Field{
                    .name = try self.allocator.dupe(u8, field_name),
                    .type = try self.allocator.dupe(u8, "auto"), // Type will be inferred
                    .expression_str = try self.allocator.dupe(u8, field_value),
                    .expression = null,
                    .owns_expression = false,
                });
            }
        }

        // Has expressions if any field has a non-simple value
        const has_expressions = true; // All branch constructors can have expressions now

        return ast.BranchConstructor{
            .branch_name = try self.allocator.dupe(u8, branch_name),
            .fields = try fields.toOwnedSlice(self.allocator),
            .has_expressions = has_expressions,
        };
    }

    fn parseBranchPayloadShape(self: *Parser, branch_line: []const u8) !ast.Shape {
        // Look for opening brace on the current line
        const brace_start = std.mem.indexOf(u8, branch_line, "{") orelse {
            // No shape specified, return empty shape
            return ast.Shape{ .fields = &.{} };
        };

        // Check if closing brace is on the same line - BUT find the MATCHING one
        const close_offset = blk: {
            var depth: i32 = 0;
            var i = brace_start;
            while (i < branch_line.len) : (i += 1) {
                if (branch_line[i] == '{') {
                    depth += 1;
                } else if (branch_line[i] == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        // Found matching closing brace
                        break :blk i - brace_start;
                    }
                }
            }
            break :blk null;
        };

        if (close_offset) |off| {
            // Single-line shape
            const content = lexer.trim(branch_line[brace_start + 1 .. brace_start + off]);
            const shape = try self.parseShape(content);
            try self.rejectBranchPayloadDefault(shape, self.current, @intCast(brace_start));
            return shape;
        }

        // Multi-line shape - collect lines until matching brace
        var shape_content = try std.ArrayList(u8).initCapacity(self.allocator, 256);
        defer shape_content.deinit(self.allocator);

        // Add content from the first line (after the opening brace)
        const first_line_content = lexer.trim(branch_line[brace_start + 1 ..]);
        if (first_line_content.len > 0) {
            try shape_content.appendSlice(self.allocator, first_line_content);
            try shape_content.append(self.allocator, ',');
        }

        // Track brace depth to handle nested types
        var brace_depth: i32 = 1;
        const start_line = self.current;

        while (self.current < self.lines.len and brace_depth > 0) {
            const line = self.lines[self.current];
            self.current += 1;

            // Skip empty lines
            const trimmed = lexer.trim(line);
            if (trimmed.len == 0) continue;

            // Count braces properly, skipping those in strings/comments
            const closing_brace_idx = indexOfBraceClose(trimmed, &brace_depth);

            if (closing_brace_idx) |end_idx| {
                // Found closing brace - extract content before it
                const final_content = lexer.trim(trimmed[0..end_idx]);
                if (final_content.len > 0) {
                    try shape_content.appendSlice(self.allocator, final_content);
                }
                // Don't back up - parseBranch expects current to be at the next line
            } else if (brace_depth > 0) {
                // Add this line's content
                try shape_content.appendSlice(self.allocator, trimmed);
                try shape_content.append(self.allocator, ',');
            }
        }

        if (brace_depth != 0) {
            return self.fail(
                .PARSE004,
                start_line,
                @intCast(brace_start),
                "unmatched '{{' in branch payload shape",
                .{},
            );
        }

        const shape = try self.parseShape(shape_content.items);
        try self.rejectBranchPayloadDefault(shape, start_line, @intCast(brace_start));
        return shape;
    }

    /// A `= <expr>` default on a branch payload field is silently dropped:
    /// payload shapes emit as union-variant structs, and only Input structs
    /// carry Zig field defaults (400_185). The author wrote a value nothing
    /// reads — and a constructor that omits the field dies in the backend on
    /// `missing struct field` despite the declared default.
    fn rejectBranchPayloadDefault(self: *Parser, shape: ast.Shape, line: usize, column: usize) !void {
        for (shape.fields) |field| {
            if (field.default != null) {
                return self.failWithHint(
                    .PARSE011,
                    line,
                    column,
                    "branch payload field '{s}' carries a default — `= <expr>` only applies to tor input fields; the emitted union drops it",
                    .{field.name},
                    "drop the `= <expr>` — every constructor supplies the field explicitly. For an omittable input, put the default on the tor's input shape instead",
                    .{},
                );
            }
        }
    }

    /// The identity-payload sibling of rejectBranchPayloadDefault: `| ok
    /// i64 = 5` carries the `= <expr>` tail in the type text rather than in
    /// a Field. `=` inside `[...]`/`(...)` stays type text — splitTypeDefault
    /// only splits at depth zero.
    fn rejectIdentityBranchDefault(self: *Parser, type_text: []const u8, line: usize, column: usize, branch_name: []const u8) !void {
        const id_split = struct_literal.splitTypeDefault(type_text);
        if (id_split.default != null) {
            return self.failWithHint(
                .PARSE011,
                line,
                column,
                "identity branch '{s}' carries a default — `= <expr>` only applies to tor input fields; the emitted union drops it",
                .{branch_name},
                "drop the `= <expr>` — every constructor supplies the payload explicitly. For an omittable input, put the default on the tor's input shape instead",
                .{},
            );
        }
    }

    /// Peel trailing `[…]` groups off a declaration type: `T[a]` → `T` with
    /// annotation "a"; `T[a,b]` → "a","b". Compiler annotations are opaque
    /// strings — ANY content is legal (digits, `!`, regexes), the `[]` lane
    /// owns the bracket on type positions unconditionally (ruled 2026-10-24).
    /// Peeled groups prepend, so `T[a][b]` reads in declaration order.
    fn splitTrailingAnnotationsOwned(
        self: *Parser,
        type_str_in: []const u8,
        anns_out: *std.ArrayList([]const u8),
    ) ![]const u8 {
        var s = type_str_in;
        while (s.len > 0 and s[s.len - 1] == ']') {
            var depth: i32 = 0;
            var j: usize = s.len;
            var open: ?usize = null;
            while (j > 0) {
                j -= 1;
                if (s[j] == ']') {
                    depth += 1;
                } else if (s[j] == '[') {
                    depth -= 1;
                    if (depth == 0) {
                        open = j;
                        break;
                    }
                }
            }
            const at = open orelse break;
            if (at == 0) break; // `[]`-led type — a slice, not a suffix
            const content = s[at + 1 .. s.len - 1];
            // `Ident[params]` is a parameterized type spelling
            // (specialization-is-synthesis: `Heap[i64]` names the concrete
            // `Heap_i64`), not a `Type[annotation]` suffix — leave the
            // brackets in the type string for canonicalize_names to rewrite.
            // Annotations (`i64[note]`, `u64[\d+]`, `Source[HTML]`) have
            // non-type content and still peel. The ident-char gate keeps
            // `[8]i64`-style array tails and `a[i64][j]` chains out.
            if (struct_literal.bracketContentIsTypeParams(content) and
                at > 0 and
                (std.ascii.isAlphanumeric(s[at - 1]) or s[at - 1] == '_')) break;
            var insert_at: usize = 0;
            var it = std.mem.splitScalar(u8, content, ',');
            while (it.next()) |piece| {
                const t = lexer.trim(piece);
                if (t.len == 0) continue;
                try anns_out.insert(self.allocator, insert_at, try self.allocator.dupe(u8, t));
                insert_at += 1;
            }
            s = s[0..at];
        }
        return s;
    }

    /// Combined trailing-suffix split for declaration type positions:
    /// `Type<phantom>[ann]` — phantom inner on the type name, annotations
    /// outermost. Loops so a reversed `Type[ann]<phantom>` also resolves.
    /// Returns the base type (borrowed); outputs are owned.
    fn splitTypeSuffixesOwned(
        self: *Parser,
        type_str_in: []const u8,
        phantom_out: *?[]const u8,
        anns_out: *std.ArrayList([]const u8),
        allow_phantom: bool,
    ) ![]const u8 {
        var s = type_str_in;
        while (s.len > 0) {
            const before = s;
            s = try self.splitTrailingAnnotationsOwned(s, anns_out);
            if (allow_phantom) {
                var p: ?[]const u8 = null;
                s = try self.splitTrailingPhantomOwned(s, &p);
                if (p) |tag| {
                    if (phantom_out.*) |old| self.allocator.free(old);
                    phantom_out.* = tag;
                }
            }
            if (s.len == before.len and s.ptr == before.ptr) break;
        }
        return s;
    }

    const HostStructParse = struct { decl: ast.HostTypeDecl, next: usize };
    const HostFieldSplit = struct { type: []const u8, module_path: ?[]const u8 };

    /// `pub const Name = struct { ... }` / `const Name = struct { ... }` → a
    /// structured HostTypeDecl. The grammar is deliberately narrow — `name:
    /// Type` fields, `//` comments, `,` separators — because anything else
    /// (methods, nested decls, defaults, phantoms, packed/explain forms)
    /// returns null and the caller emits every line as a host_line, byte-
    /// identical to the pre-existing passthrough. The win for the lines that
    /// DO read: field types become ast.Field, `module/path:Type` splits into
    /// module_path (same rule as tor signatures — the colon outside
    /// brackets), `writeFieldType` emits the qualified Zig path, and the
    /// type-home backfill pulls the referenced module into emission.
    ///
    /// The lift fires only when BOTH hold: the decl sits at host top level
    /// (indent 0 — an indented `const X = struct { ... }` is a nested decl
    /// inside another host struct and lifting it out of lexical scope
    /// breaks references like `Outer.Inner`), and at least one parsed field
    /// carries a `module/path:Type` spelling (module_path != null — the
    /// only reason the structured parse exists; without one, lifting would
    /// only rewrite field types through the emitter's heuristic and could
    /// separate the decl from sibling host aliases it references).
    fn parseHostStructDecl(self: *Parser) !?HostStructParse {
        if (lexer.getIndent(self.lines[self.current]) != 0) return null;
        const trimmed = lexer.trim(self.lines[self.current]);
        var rest = trimmed;
        if (std.mem.startsWith(u8, rest, "pub ")) rest = lexer.trim(rest[4..]);
        if (!std.mem.startsWith(u8, rest, "const ")) return null;
        rest = lexer.trim(rest[6..]);
        var name_end: usize = 0;
        while (name_end < rest.len and (std.ascii.isAlphanumeric(rest[name_end]) or rest[name_end] == '_' or rest[name_end] == '-')) name_end += 1;
        if (name_end == 0) return null;
        const name = rest[0..name_end];
        rest = lexer.trim(rest[name_end..]);
        if (!std.mem.startsWith(u8, rest, "=")) return null;
        rest = lexer.trim(rest[1..]);
        if (!std.mem.startsWith(u8, rest, "struct")) return null;
        rest = lexer.trim(rest[6..]);
        if (rest.len == 0 or rest[0] != '{') return null;
        rest = rest[1..];

        var fields = std.ArrayList(ast.Field).initCapacity(self.allocator, 8) catch return error.OutOfMemory;
        // Every `return null` below hands the decl back to host_line
        // passthrough — the list and its duped strings must not leak.
        // On success toOwnedSlice empties the list, so this is a no-op.
        defer {
            for (fields.items) |*f| f.deinit(self.allocator);
            fields.deinit(self.allocator);
        }
        var cursor = rest;
        var scan = self.current;
        var has_module_path = false;
        while (true) {
            cursor = lexer.trim(cursor);
            if (cursor.len == 0 or std.mem.startsWith(u8, cursor, "//")) {
                if (scan + 1 >= self.lines.len) return null;
                scan += 1;
                cursor = self.lines[scan];
                continue;
            }
            if (cursor[0] == '}') {
                var tail = lexer.trim(cursor[1..]);
                if (std.mem.startsWith(u8, tail, ";")) tail = lexer.trim(tail[1..]);
                if (tail.len != 0 and !std.mem.startsWith(u8, tail, "//")) return null;
                break;
            }
            const colon = std.mem.indexOfScalar(u8, cursor, ':') orelse return null;
            const fname = lexer.trim(cursor[0..colon]);
            if (fname.len == 0) return null;
            for (fname) |fc| {
                if (!(std.ascii.isAlphanumeric(fc) or fc == '_' or fc == '-')) return null;
            }
            // A field list takes each emitted name once — the same law
            // PARSE010 enforces on tor inputs and branch payloads. A second
            // `x`, or `a-b` beside `a_b` (kebab mangles to snake at emit),
            // reaches Zig as `duplicate struct member name` — host noise
            // naming a symbol the author never wrote (rung 3). Refuse at
            // the author's text; `fname` is a subslice of the line `scan`
            // tracks, so the caret lands on the second field's name.
            for (fields.items) |earlier| {
                if (!struct_literal.emittedFieldNameEql(earlier.name, fname)) continue;
                const fcol = @intFromPtr(fname.ptr) - @intFromPtr(self.lines[scan].ptr) + 1;
                if (std.mem.eql(u8, earlier.name, fname)) {
                    return self.fail(
                        .PARSE010,
                        scan + 1,
                        fcol,
                        "field '{s}' is bound twice in host struct '{s}' — a field list takes each name once",
                        .{ fname, name },
                    );
                }
                return self.fail(
                    .PARSE010,
                    scan + 1,
                    fcol,
                    "fields '{s}' and '{s}' in host struct '{s}' write the same member — '-' and '_' are one identifier in the emitted struct; rename one",
                    .{ earlier.name, fname, name },
                );
            }
            const tstart = colon + 1;
            var tend = tstart;
            while (tend < cursor.len) {
                const c = cursor[tend];
                if (c == ',' or c == '}') break;
                if (c == '/' and tend + 1 < cursor.len and cursor[tend + 1] == '/') break;
                if (c == '(' or c == '{' or c == '=' or c == '<' or c == '>') return null;
                tend += 1;
            }
            const ftype = lexer.trim(cursor[tstart..tend]);
            if (ftype.len == 0) return null;
            const split = try self.splitHostFieldType(ftype);
            if (split.module_path != null) has_module_path = true;
            try fields.append(self.allocator, .{
                .name = try self.allocator.dupe(u8, fname),
                .type = split.type,
                .module_path = split.module_path,
            });
            cursor = cursor[tend..];
            if (cursor.len > 0 and cursor[0] == ',') cursor = cursor[1..];
            if (std.mem.startsWith(u8, lexer.trim(cursor), "//")) {
                if (scan + 1 >= self.lines.len) return null;
                scan += 1;
                cursor = self.lines[scan];
            }
        }
        // No `module/path:Type` field — nothing the structured parse can
        // help with; hand the decl back to host_line passthrough verbatim.
        if (!has_module_path) return null;
        return .{
            .decl = .{
                .name = try self.allocator.dupe(u8, name),
                .shape = .{ .fields = fields.toOwnedSlice(self.allocator) catch return error.OutOfMemory },
                .module = try self.allocator.dupe(u8, self.module_name),
            },
            .next = scan + 1,
        };
    }

    /// `?*domain/events:NoteRegionJSON` → `{ ?*NoteRegionJSON, domain/events }`:
    /// the tor-signature split — strip the pointer/slice/optional prefix,
    /// take the first colon outside brackets, keep the prefix with the base
    /// type so writeFieldType re-emits `?* + module + . + base`.
    fn splitHostFieldType(self: *Parser, type_str: []const u8) !HostFieldSplit {
        var t = type_str;
        var prefix: []const u8 = "";
        const prefixes = [_][]const u8{ "[]const ", "?*const ", "*const ", "[]", "?*", "?", "*" };
        for (prefixes) |p| {
            if (std.mem.startsWith(u8, t, p)) {
                prefix = p;
                t = t[p.len..];
                break;
            }
        }
        var depth: i32 = 0;
        for (t, 0..) |c, idx| {
            if (c == '[') {
                depth += 1;
            } else if (c == ']') {
                depth -= 1;
            } else if (c == ':' and depth == 0) {
                return .{
                    .type = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ prefix, t[idx + 1 ..] }) catch return error.OutOfMemory,
                    .module_path = self.allocator.dupe(u8, t[0..idx]) catch return error.OutOfMemory,
                };
            }
        }
        return .{
            .type = self.allocator.dupe(u8, type_str) catch return error.OutOfMemory,
            .module_path = null,
        };
    }

    /// Cross-module type references use slash-separated module qualifiers — the
    /// same separator as imports (`std/parser`) and call sites
    /// (`std/parser:parse`, rejected dotted by `rejectDotNamespace`). This is the
    /// type-reference twin of that rule: one language rule (`.` is not a namespace
    /// separator), one error code (KORU035), two syntactic sites. The `.` test is
    /// unambiguous here: this path is reached only when a `:` type-selector is
    /// present, and genuine Zig types (`std.mem.Allocator`) never carry a `:`.
    fn rejectDottedModuleQualifier(self: *Parser, module_path: []const u8, base_type: []const u8) !void {
        if (std.mem.indexOfScalar(u8, module_path, '.') == null) return;
        // Locate the offending `module.path:` text rather than blaming the cursor,
        // which has usually drifted past the declaration by shape-parse time.
        const needle = try std.fmt.allocPrint(self.allocator, "{s}:{s}", .{ module_path, base_type });
        var report_line: usize = self.current + 1;
        var report_col: usize = 1;
        for (self.lines, 0..) |line_text, idx| {
            if (std.mem.indexOf(u8, line_text, needle)) |col| {
                report_line = idx + 1;
                report_col = col + 1;
                break;
            }
        }
        return self.fail(
            .KORU035,
            report_line,
            report_col,
            "'.' is not a namespace separator in '{s}' — use '/' (e.g. 'std/io:Type', not 'std.io:Type'). '.' is member access after ':'.",
            .{module_path},
        );
    }

    /// Collect a leading `[a | b]` annotation block's entries into `out` —
    /// delimiting through the block tokenizer (nesting- and string-aware per
    /// annotation_parser's invariant), not a naive bracket scan. Returns the
    /// text after the closing `]`, or null when `text` doesn't open with `[`.
    /// `what` names the construct for the missing-`]` diagnostic.
    fn collectBracketAnnotations(
        self: *Parser,
        text: []const u8,
        err_line: usize,
        err_col: usize,
        comptime what: []const u8,
        out: *std.ArrayList([]const u8),
    ) !?[]const u8 {
        if (!lexer.startsWith(text, "[")) return null;
        const rel_close = annotation_parser.findBlockClose(text[1..]) orelse {
            return self.fail(.PARSE003, err_line, err_col, what ++ " annotation missing closing ']'", .{});
        };
        const entries = try annotation_parser.splitEntries(self.allocator, text[1 .. rel_close + 1]);
        defer self.allocator.free(entries);
        for (entries) |entry| {
            try out.append(self.allocator, try self.allocator.dupe(u8, entry));
        }
        return text[rel_close + 2 ..];
    }

    /// Collect continuation-line branches (`|`/`!` rows) into `branches` until
    /// a non-continuation line: effect branches gather their indented
    /// resume-arm sum, `!` must precede `|`, effect-branch obligation markers
    /// are validated, and duplicate branch names are a PARSE003.
    fn parseTrailingBranches(self: *Parser, branches: *std.ArrayList(ast.Branch)) !void {
        var seen_terminal_branch: bool = false;
        while (self.current < self.lines.len) {
            const next_line = self.lines[self.current];
            if (!lexer.isBranchContinuation(next_line)) break;

            // Capture the branch's line BEFORE parseBranch advances self.current,
            // so the KORU023 error points at the offending branch line.
            const branch_line = self.current + 1;
            var branch = try self.parseBranch();

            // Indented `|` lines under a `!` are its resume-arm sum (210_092);
            // base-indent `|` lines fall through as terminal siblings.
            if (branch.kind == .effect) {
                try self.collectIndentedResumeArms(&branch, lexer.getIndent(self.lines[branch_line - 1]));
            }

            // Ordering rule: effect `!` branches must precede terminal `|` branches.
            if (branch.kind == .effect and seen_terminal_branch) {
                try errors.terminalBeforeEffect(&self.reporter, branch_line, 1, branch.name, .decl);
            }
            if (branch.kind == .terminal) seen_terminal_branch = true;

            // Reject incoherent obligation markers on effect-branch signatures.
            try self.validateEffectBranchObligation(branch, branch_line);

            // Check for duplicate branch names
            for (branches.items) |existing| {
                if (std.mem.eql(u8, existing.name, branch.name)) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "duplicate branch name '{s}'",
                        .{branch.name},
                    );
                }
            }

            try branches.append(self.allocator, branch);
        }
    }

    /// Effect branches fire 0-to-N times, so obligation markers on their
    /// signature are read from the effect-branch's own scope (see the obligation
    /// model). Two marker directions are incoherent at 0-to-N firing and are
    /// rejected here, at the signature level — never by inspecting a proc body:
    ///
    ///   - payload `<!state>` (discharge): promises to discharge a received
    ///     obligation exactly once via a branch that may fire zero or many
    ///     times. Forbidden. (Issue `<state!>` IS fine: the proc creates one
    ///     obligation per firing and hands it in — see 400_105.)
    ///   - resume `<state!>` (issue): hands the proc a fresh obligation that
    ///     escapes the firing un-discharged. Forbidden. (Discharge `<!state>`
    ///     IS fine: cleaned up in-scope, handed back — see 400_106.)
    ///
    /// Marker direction is purely positional: leading `!` = discharge,
    /// trailing `!` = issue (the convention in phantom_parser + auto_discharge).
    fn validateEffectBranchObligation(self: *Parser, branch: ast.Branch, branch_line: usize) !void {
        if (branch.kind != .effect) return;

        // Payload (proc → handler): a discharge marker is the forbidden
        // "discharge an outer obligation 0-to-N times" promise.
        for (branch.payload.fields) |field| {
            if (field.phantom) |raw| {
                const ph = lexer.trim(raw);
                if (ph.len > 0 and ph[0] == '!') {
                    const col = self.columnOfInLine(branch_line, ph);
                    return self.failWithHint(
                        .KORU027,
                        branch_line,
                        col,
                        "effect branch payload cannot discharge an obligation",
                        .{},
                        "a `!` effect branch fires 0-to-N times, so `<{s}>` (discharge) is incoherent — drop the leading `!` for plain state matching, or issue one obligation per firing with `<{s}!>`",
                        .{ ph, ph[1..] },
                    );
                }
            }
        }

        // Resume (handler → proc): an issue marker is the forbidden
        // "hand back a fresh obligation that escapes the firing" promise.
        if (branch.resume_phantom) |raw| {
            const rp = lexer.trim(raw);
            if (rp.len > 0 and rp[rp.len - 1] == '!') {
                const col = self.columnOfInLine(branch_line, rp);
                return self.failWithHint(
                    .KORU027,
                    branch_line,
                    col,
                    "effect branch resume type cannot issue an obligation",
                    .{},
                    "a `!` effect branch fires 0-to-N times, so resuming `<{s}>` (issue) would let the obligation escape un-discharged — drop the trailing `!`, or discharge in-scope with `<!{s}>`",
                    .{ rp, rp[0 .. rp.len - 1] },
                );
            }
        }

        // Resume arms: each arm IS a resume, so the same issue-forbidden rule
        // applies per arm (discharge `<!state>` stays legal per arm, like 400_106).
        if (branch.resume_arms) |arms| {
            for (arms) |*arm| {
                if (arm.phantom) |raw| {
                    const ap = lexer.trim(raw);
                    if (ap.len > 0 and ap[ap.len - 1] == '!') {
                        const col = self.columnOfInLine(branch_line, ap);
                        return self.failWithHint(
                            .KORU027,
                            branch_line,
                            col,
                            "resume arm '{s}' cannot issue an obligation",
                            .{arm.name},
                            "a `!` effect branch fires 0-to-N times, so resuming `<{s}>` (issue) would let the obligation escape un-discharged — drop the trailing `!`, or discharge in-scope with `<!{s}>`",
                            .{ ap, ap[0 .. ap.len - 1] },
                        );
                    }
                }
            }
        }
    }

    /// Locate the 1-based column of `needle` on the given 1-based source line,
    /// for caret placement. Falls back to column 1 if not found.
    fn columnOfInLine(self: *Parser, line_1based: usize, needle: []const u8) usize {
        if (line_1based == 0 or line_1based > self.lines.len) return 1;
        const line_text = self.lines[line_1based - 1];
        if (std.mem.indexOf(u8, line_text, needle)) |idx| return idx + 1;
        return 1;
    }

    /// Find the first `|` at bracket depth 0 in a decl-branch line body, or null.
    /// Used to split same-line resume arms off an effect branch head
    /// (`ask i32 | halved i32 | timeout` → split at the first `|`).
    /// The `>` of a `->` arrow is NOT a closing angle bracket — skip it so a
    /// head like `ask i32 -> i32 | ...` still splits (and then gets rejected
    /// by the both-forms check, with the right error).
    fn findDepth0Pipe(content: []const u8) ?usize {
        var depth: i32 = 0;
        for (content, 0..) |c, idx| {
            if (c == '[' or c == '{' or c == '(' or c == '<') {
                depth += 1;
            } else if (c == '>' and idx > 0 and content[idx - 1] == '-') {
                // `->` arrow, not a bracket
            } else if (c == ']' or c == '}' or c == ')' or c == '>') {
                depth -= 1;
            } else if (depth == 0 and c == '|') {
                return idx;
            }
        }
        return null;
    }

    /// Strip a trailing `<...>` phantom from a type string. Returns the type
    /// without the phantom; writes the phantom content (if any) to `phantom_out`.
    /// Same angle-scan as branch payloads and `-> T` resume types.
    fn splitTrailingPhantom(type_str: []const u8, phantom_out: *?[]const u8) []const u8 {
        phantom_out.* = null;
        if (type_str.len == 0 or type_str[type_str.len - 1] != '>') return type_str;
        var angle_depth: i32 = 0;
        var j: usize = type_str.len - 1;
        const end_pos = j;
        var start_pos: ?usize = null;
        while (j > 0) : (j -= 1) {
            if (type_str[j] == '>') {
                angle_depth += 1;
            } else if (type_str[j] == '<') {
                angle_depth -= 1;
                if (angle_depth == 0) {
                    start_pos = j;
                    break;
                }
            }
        }
        if (start_pos) |start| {
            if (start > 0) {
                const content = type_str[start + 1 .. end_pos];
                if (content.len > 0) {
                    phantom_out.* = content;
                    return lexer.trim(type_str[0..start]);
                }
            }
        }
        return type_str;
    }

    /// `splitTrailingPhantom` with an owned phantom: the returned tag is a
    /// fresh dupe, which is what every caller ended up doing with the slice.
    fn splitTrailingPhantomOwned(self: *Parser, type_str: []const u8, phantom_out: *?[]const u8) ![]const u8 {
        var phantom_src: ?[]const u8 = null;
        const base = splitTrailingPhantom(type_str, &phantom_src);
        if (phantom_src) |p| {
            // A qualified phantom tag (`string<std.io:allocated!>`) is a module
            // reference — `.` is member access, `/` the namespace separator.
            // Same KORU035 rule as type refs, one more position.
            var pieces = std.mem.splitScalar(u8, p, ',');
            while (pieces.next()) |piece| {
                const tag = std.mem.trim(u8, std.mem.trimRight(u8, piece, "!?"), " ");
                if (std.mem.indexOfScalar(u8, tag, ':')) |mc| {
                    try self.rejectDottedModuleQualifier(tag[0..mc], tag[mc + 1 ..]);
                }
            }
            const dup = try self.allocator.dupe(u8, p);
            // Canonicalize the qualifier `/`->`.`, same rule parseQualifiedPath
            // applies to call sites — downstream resolution keys on the
            // dotted form (`app/lib:live` resolves as `app.lib:live`).
            var in_qualifier = true;
            for (dup) |*c| {
                if (c.* == ',') {
                    in_qualifier = true;
                } else if (c.* == ':') {
                    in_qualifier = false;
                } else if (in_qualifier and c.* == '/') {
                    c.* = '.';
                }
            }
            phantom_out.* = dup;
        } else {
            phantom_out.* = null;
        }
        return base;
    }

    /// Every `{`-led type in a declaration position is a field list — run the
    /// one field parser on it so a fused field (`b: i64 c: i64`, comma
    /// dropped), a nameless field, or a typeless one refuses here instead of
    /// reaching the emitter as verbatim record text and dying in backend Zig.
    /// The record-return (`-> {}`), record-resume (`-> {}` on `!`), and
    /// resume-arm (`| arm {}`) positions share this validator (210_276/279/282).
    fn rejectMalformedRecordType(
        self: *Parser,
        record_text: []const u8,
        report_line: usize,
        comptime what: []const u8,
    ) !void {
        const fields = struct_literal.parseFields(self.allocator, record_text) catch |err| {
            if (err == error.OutOfMemory) return err;
            // In a type list the dropped side of `name:` is the field's TYPE —
            // keep the type-position wording the shape pins assert rather than
            // the shared parser's value-position phrasing.
            if (err == error.TypelessField) {
                const fname = struct_literal.emptyValueFieldName(self.allocator, record_text) orelse "?";
                return self.fail(.PARSE003, report_line, 1, "malformed " ++ what ++ " `{s}` — field '{s}' carries no type", .{ record_text, fname });
            }
            if (err == error.NamelessField) {
                return self.fail(.PARSE003, report_line, 1, "malformed " ++ what ++ " `{s}` — a field carries no name", .{record_text});
            }
            const detail = struct_literal.describeErrorIn(self.allocator, err, record_text);
            return self.fail(.PARSE003, report_line, 1, "malformed " ++ what ++ " `{s}` — {s}", .{ record_text, detail });
        };
        for (fields) |f| {
            if (f.name.len == 0) {
                return self.fail(.PARSE003, report_line, 1, "malformed " ++ what ++ " `{s}` — a field carries no name", .{record_text});
            }
            if (std.mem.trim(u8, f.value, " \t").len == 0) {
                return self.fail(.PARSE003, report_line, 1, "malformed " ++ what ++ " `{s}` — field '{s}' carries no type", .{ record_text, f.name });
            }
        }
    }

    /// Parse one resume arm: `name`, `name Type`, or `name Type<phantom>`.
    fn parseResumeArm(self: *Parser, content: []const u8, line_index: usize) !ast.ResumeArm {
        const trimmed = lexer.trim(content);
        if (trimmed.len == 0) {
            return self.fail(
                .PARSE003,
                line_index + 1,
                1,
                "empty resume arm - expected 'name' or 'name Type' after '|'",
                .{},
            );
        }
        if (std.mem.indexOf(u8, trimmed, "->") != null) {
            return self.fail(
                .PARSE003,
                line_index + 1,
                1,
                "'->' is not allowed in a resume arm - the arm's type IS what the handler resumes with",
                .{},
            );
        }

        // Arm name: first whitespace-delimited token. `-` is kebab word-glue,
        // same as branch names.
        var name_end: usize = 0;
        while (name_end < trimmed.len and trimmed[name_end] != ' ' and trimmed[name_end] != '\t') : (name_end += 1) {}
        const arm_name = trimmed[0..name_end];
        try self.rejectSnakeName(arm_name, line_index, "resume arm");

        var phantom: ?[]const u8 = null;
        var type_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
        const type_src = try self.splitTypeSuffixesOwned(lexer.trim(trimmed[name_end..]), &phantom, &type_annotations, true);

        // A `{`-led arm type is a record field list — the same text a record
        // return or record resume carries; validate it before the emitter
        // splices it verbatim into the resume union (210_282).
        if (type_src.len > 0 and type_src[0] == '{') {
            try self.rejectMalformedRecordType(type_src, line_index + 1, "record resume arm");
        }

        // Same wall as branch payloads: `()` is not a type; a payload-less
        // arm is spelled by omission (`| timeout`).
        if (std.mem.eql(u8, type_src, "()")) {
            return self.fail(
                .PARSE003,
                line_index + 1,
                1,
                "'()' is not a payload type - a payload-less resume arm is spelled by omission (write `| {s}`)",
                .{arm_name},
            );
        }

        return ast.ResumeArm{
            .name = try self.allocator.dupe(u8, arm_name),
            .type = if (type_src.len > 0) try self.allocator.dupe(u8, type_src) else null,
            .phantom = phantom,
            .type_annotations = try type_annotations.toOwnedSlice(self.allocator),
        };
    }

    /// Parse a same-line resume-arm tail: `| halved i32 | timeout` (leading `|`
    /// included). Segments are split on depth-0 `|`.
    fn parseResumeArmList(self: *Parser, arms_src: []const u8, line_index: usize) ![]const ast.ResumeArm {
        var arms = try std.ArrayList(ast.ResumeArm).initCapacity(self.allocator, 2);
        errdefer {
            for (arms.items) |*arm| arm.deinit(self.allocator);
            arms.deinit(self.allocator);
        }

        var rest = arms_src;
        while (rest.len > 0) {
            std.debug.assert(rest[0] == '|');
            const body = rest[1..];
            const next_pipe = findDepth0Pipe(body);
            const segment = if (next_pipe) |np| body[0..np] else body;
            rest = if (next_pipe) |np| body[np..] else "";
            try arms.append(self.allocator, try self.parseResumeArm(segment, line_index));
        }

        try self.rejectDuplicateResumeArms(arms.items, line_index);
        return try arms.toOwnedSlice(self.allocator);
    }

    fn rejectDuplicateResumeArms(self: *Parser, arms: []const ast.ResumeArm, line_index: usize) !void {
        for (arms, 0..) |*arm, i| {
            for (arms[0..i]) |*earlier| {
                if (std.mem.eql(u8, earlier.name, arm.name)) {
                    return self.fail(
                        .PARSE003,
                        line_index + 1,
                        1,
                        "duplicate resume arm name '{s}'",
                        .{arm.name},
                    );
                }
            }
        }
    }

    /// Multi-arm resume sum, indented form (210_092): `|` lines indented under
    /// a `!` decl line are that effect's resume arms — exactly ONE level in,
    /// all aligned. Base-indent `|` lines remain the event's terminal branches.
    /// Called from the decl-branch collection loops right after parseBranch
    /// returns an effect branch; consumes the arm lines.
    fn collectIndentedResumeArms(self: *Parser, branch: *ast.Branch, effect_indent: usize) !void {
        // Called immediately after parseBranch consumed the `!` decl line, so
        // self.current is that line's 1-based parser coordinate — the value a
        // diagnostic about the `!` signature itself must name before the arm
        // scan below advances the cursor.
        const effect_line = self.current;
        var arms = try std.ArrayList(ast.ResumeArm).initCapacity(self.allocator, 2);
        errdefer {
            for (arms.items) |*arm| arm.deinit(self.allocator);
            arms.deinit(self.allocator);
        }

        var arm_indent: ?usize = null;
        while (self.current < self.lines.len) {
            const line = self.lines[self.current];
            if (!lexer.isBranchContinuation(line)) break;
            const indent = lexer.getIndent(line);
            if (indent <= effect_indent) break; // base-indent sibling branch

            const line_trimmed = lexer.trim(line);
            if (line_trimmed[0] == '!') {
                return self.fail(
                    .PARSE003,
                    self.current + 1,
                    1,
                    "effect branches never nest - composition lives in the '|' resume arms",
                    .{},
                );
            }
            if (arm_indent) |ai| {
                if (indent != ai) {
                    return self.fail(
                        .PARSE003,
                        self.current + 1,
                        1,
                        "resume arms must align at exactly one level under their effect branch",
                        .{},
                    );
                }
            } else {
                arm_indent = indent;
            }

            var content = lexer.trim(line_trimmed[1..]);
            if (lexer.commentStart(content)) |comment_idx| {
                content = lexer.trim(content[0..comment_idx]);
            }
            try arms.append(self.allocator, try self.parseResumeArm(content, self.current));
            self.current += 1;
        }

        if (arms.items.len == 0) return;

        if (branch.resume_type != null) {
            return self.fail(
                .PARSE003,
                effect_line,
                1,
                "effect branch cannot declare both a '-> T' resume and named resume arms - the arms are the resume",
                .{},
            );
        }

        // Merge with any same-line arms (mixed spelling is legal: arms riding
        // the `!` line plus indented continuation arms are one flat sum).
        if (branch.resume_arms) |existing| {
            var merged = try std.ArrayList(ast.ResumeArm).initCapacity(self.allocator, existing.len + arms.items.len);
            errdefer merged.deinit(self.allocator);
            try merged.appendSlice(self.allocator, existing);
            try merged.appendSlice(self.allocator, arms.items);
            arms.clearRetainingCapacity();
            self.allocator.free(@constCast(existing));
            branch.resume_arms = try merged.toOwnedSlice(self.allocator);
        } else {
            branch.resume_arms = try arms.toOwnedSlice(self.allocator);
        }
        try self.rejectDuplicateResumeArms(branch.resume_arms.?, self.current - 1);
    }

    fn parseBranch(self: *Parser) !ast.Branch {
        const line = self.lines[self.current];
        const trimmed = lexer.trim(line);

        // We'll consume this line
        self.current += 1;

        // Detect branch kind from prefix: `|` = terminal, `!` = effect.
        // isBranchContinuation already validated the first char so we trust it here.
        const branch_kind: ast.BranchKind = if (trimmed.len > 0 and trimmed[0] == '!') .effect else .terminal;
        const after_bar = lexer.trim(trimmed[1..]);

        // Deferred branch decl (`| &<branch>`) — REMOVED (retired 2026-07-15,
        // frag-deferred-deref-repudiated). Rejected loudly instead of parsed.
        var branch_start = after_bar;
        if (lexer.startsWith(after_bar, "&")) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "deferred branch `| &<branch>` was removed — the deferred/deref mechanism is retired. Declare the call site with a required effect-branch instead.",
                .{},
            );
        }

        // Check for ?! prefix (panic branch) before ? (optional).
        // `?!` is ONE marker: omit handler => synthesized @panic(...)
        // (UNSAFE to ignore). Not `?` (optional) + `!` (effect).
        var is_panic = false;
        var is_optional = false;
        if (lexer.startsWith(branch_start, "?!")) {
            is_panic = true;
            branch_start = lexer.trim(branch_start[2..]);
        } else if (lexer.startsWith(branch_start, "?")) {
            is_optional = true;
            branch_start = lexer.trim(branch_start[1..]);
        }

        // Raw-quoted branch name in a DECL: | `…` or | […] — the same two
        // source encodings continuations accept (quote-decode). The inner
        // content IS the name, byte-for-byte; raw names skip identifier
        // validation (names are bytes). A branch declared with the raw name
        // `*` is a name-CLASS: it matches any handled branch name that no
        // other declared branch matches exactly (see branch contract checks).
        // Extracted before comment/resume/brace scanning so name bytes stay
        // opaque to all later scans.
        var raw_branch_name: ?[]const u8 = null;
        if (branch_start.len > 0 and branch_start[0] == '`') {
            const close = std.mem.indexOfScalarPos(u8, branch_start, 1, '`') orelse {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "unterminated raw branch name - missing closing '`'",
                    .{},
                );
            };
            raw_branch_name = branch_start[1..close];
            branch_start = lexer.trim(branch_start[close + 1 ..]);
        } else if (branch_start.len > 0 and branch_start[0] == '[') {
            var depth: i32 = 0;
            var close: ?usize = null;
            for (branch_start, 0..) |c, idx| {
                if (c == '[') {
                    depth += 1;
                } else if (c == ']') {
                    depth -= 1;
                    if (depth == 0) {
                        close = idx;
                        break;
                    }
                }
            }
            const end = close orelse {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "unterminated raw branch name - missing closing ']'",
                    .{},
                );
            };
            raw_branch_name = branch_start[1..end];
            branch_start = lexer.trim(branch_start[end + 1 ..]);
        }

        // Strip inline comments (// ...) so they don't leak into types or annotations.
        // This must happen before any brace/phantom/annotation parsing.
        if (lexer.commentStart(branch_start)) |comment_idx| {
            branch_start = lexer.trim(branch_start[0..comment_idx]);
        }

        // Multi-arm resume sum, single-line form (210_093):
        //     ! ask i32 | halved i32 | timeout
        // `|` segments riding the `!` line at depth 0 are the effect's resume
        // arms. Split them off BEFORE resume-type/payload scanning so the head
        // parses exactly like a plain effect branch. Only effect branches carry
        // arms; a depth-0 `|` on a terminal decl line never occurs (terminal
        // branches are one per line by construction).
        var resume_arms: ?[]const ast.ResumeArm = null;
        errdefer if (resume_arms) |arms| {
            for (arms) |*arm| {
                var mutable_arm = arm.*;
                mutable_arm.deinit(self.allocator);
            }
            self.allocator.free(@constCast(arms));
        };
        if (branch_kind == .effect) {
            if (findDepth0Pipe(branch_start)) |split_idx| {
                const arms_src = branch_start[split_idx..];
                branch_start = lexer.trim(branch_start[0..split_idx]);
                resume_arms = try self.parseResumeArmList(arms_src, self.current - 1);
            }
        }

        // Detect resume type: `-> ResumeT` suffix on effect branches.
        // Scan at bracket/brace depth 0 so we don't trip on `->` inside a struct
        // payload `{ ... }` or a phantom-state `[...]`.
        var resume_type: ?[]const u8 = null;
        var resume_phantom: ?[]const u8 = null;
        {
            var depth: i32 = 0;
            var idx: usize = 0;
            while (idx + 1 < branch_start.len) : (idx += 1) {
                const c = branch_start[idx];
                if (c == '[' or c == '{' or c == '(' or c == '<') {
                    depth += 1;
                } else if (c == ']' or c == '}' or c == ')' or c == '>') {
                    depth -= 1;
                } else if (depth == 0 and c == '-' and branch_start[idx + 1] == '>') {
                    // `->` is the bare-return arrow and belongs on the EVENT
                    // signature (`event x {} -> T`). On a terminal `|` branch
                    // DECL it is illegal — only effect `!` branches carry a
                    // `-> ResumeT` resume type. (A `->` in a branch HANDLER is
                    // fine: that produces the value and is parsed elsewhere.)
                    if (branch_kind == .terminal) {
                        return self.fail(
                            .PARSE003,
                            self.current,
                            1,
                            "'->' is not allowed in a continuation branch declaration - the bare-return arrow belongs on the tor signature (`tor x {{}} -> T`), not a `|` branch",
                            .{},
                        );
                    }
                    var rt = lexer.trim(branch_start[idx + 2 ..]);
                    // Phantom-capture the resume type, same as a branch payload:
                    // `-> *R<!state>` → resume_type `*R`, resume_phantom `!state`.
                    // (Read from the effect-branch scope: `<!state>` discharges here.)
                    rt = try self.splitTrailingPhantomOwned(rt, &resume_phantom);
                    if (rt.len > 0) {
                        resume_type = try self.allocator.dupe(u8, rt);
                    }
                    branch_start = lexer.trim(branch_start[0..idx]);
                    break;
                }
            }
        }

        // Single-field record resume (`! ask -> { a: i64 }`) collapses to the
        // scalar `! ask -> i64`; only a 2+-field record earns the braces. (210_150)
        // Same validation as the record-return check above: every `{`-led
        // resume type is a field list — parse it before the collapse verdict.
        if (resume_type) |rt| {
            const rt_trimmed = std.mem.trim(u8, rt, " \t");
            if (rt_trimmed.len > 0 and rt_trimmed[0] == '{') {
                try self.rejectMalformedRecordType(rt, self.current, "record resume");
                if (isSingleFieldRecordType(rt)) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "single field in record resume `{s}` — collapse to the scalar `-> <type>`; a record resume is for two or more fields",
                        .{rt},
                    );
                }
            }
        }

        // An effect's resume is EITHER a single anonymous `-> T` OR a named
        // sum of arms — never both (the arms ARE the resume).
        if (resume_type != null and resume_arms != null) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "effect branch cannot declare both a '-> T' resume and named resume arms - the arms are the resume",
                .{},
            );
        }

        // Check for struct shape { ... } vs identity type
        const brace_idx = std.mem.indexOf(u8, branch_start, "{");

        var annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 4);
        errdefer {
            for (annotations.items) |ann| self.allocator.free(ann);
            annotations.deinit(self.allocator);
        }

        // Identity branch syntax: | branch Type or | branch Type[annotation]
        // Struct branch syntax: | branch { field: Type } or | branch { field: Type }[annotation]
        if (brace_idx == null) {
            // Identity branch: | branch Type[annotation]
            // Find branch name (first identifier token). `-` is a legal Koru
            // name-char (kebab) and is normalized to `_` downstream; without it
            // here, `| not-found` would split into name `not` + bogus type
            // `-found`. The `->` resume-type case is already stripped above, so a
            // `-` at this point is always kebab word-glue.
            var branch_name: []const u8 = undefined;
            var after_name: []const u8 = undefined;
            if (raw_branch_name) |rn| {
                // Raw-quoted name already extracted; no identifier validation.
                branch_name = rn;
                after_name = branch_start;
            } else {
                var name_end: usize = 0;
                while (name_end < branch_start.len and
                    (std.ascii.isAlphanumeric(branch_start[name_end]) or
                        branch_start[name_end] == '_' or branch_start[name_end] == '-'))
                {
                    name_end += 1;
                }

                if (name_end == 0) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "branch missing name",
                        .{},
                    );
                }

                branch_name = branch_start[0..name_end];

                try self.rejectSnakeName(branch_name, self.current - 1, "branch");

                // Validate branch name is a valid identifier
                if (!isValidIdentifier(branch_name)) {
                    return self.fail(
                        .PARSE003,
                        self.current,
                        1,
                        "invalid branch name '{s}' - must be a valid identifier",
                        .{branch_name},
                    );
                }
                after_name = branch_start[name_end..];
            }

            // Rest is the type, possibly with [annotation]
            const type_and_annotation = lexer.trim(after_name);

            // `()` is not a type — an empty payload is spelled by OMISSION
            // (`! ask`, `| done`). The unit exists only on the value side
            // (the proc calls `ask()` positionally). Rejected here so the
            // ML/Rust unit instinct gets a guiding koru-level diagnostic
            // instead of a misleading KORU030 three stages later.
            if (std.mem.eql(u8, type_and_annotation, "()")) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "'()' is not a payload type - an empty payload is spelled by omission (write `! {s}`; resume arms may follow: `! {s} | ok i32 | fail`)",
                    .{ branch_name, branch_name },
                );
            }

            // Check if this is an empty payload (just branch name, no type)
            if (type_and_annotation.len == 0) {
                // Empty payload - like | done
                return ast.Branch{
                    .name = try self.allocator.dupe(u8, branch_name),
                    .payload = ast.Shape{ .fields = &.{} },
                    .is_optional = is_optional,
                    .is_panic = is_panic,
                    .kind = branch_kind,
                    .resume_type = resume_type,
                    .resume_phantom = resume_phantom,
                    .resume_arms = resume_arms,
                    .annotations = try annotations.toOwnedSlice(self.allocator),
                };
            }

            // Wildcard payload: | branch *
            // Means "has bindable payload, shape unspecified". Distinguishable from
            // identity (| branch *T[state]) because bare `*` has no following type.
            if (std.mem.eql(u8, type_and_annotation, "*")) {
                return ast.Branch{
                    .name = try self.allocator.dupe(u8, branch_name),
                    .payload = ast.Shape{
                        .fields = &.{},
                        .is_wildcard = true,
                    },
                    .is_optional = is_optional,
                    .is_panic = is_panic,
                    .kind = branch_kind,
                    .resume_type = resume_type,
                    .resume_phantom = resume_phantom,
                    .resume_arms = resume_arms,
                    .annotations = try annotations.toOwnedSlice(self.allocator),
                };
            }

            // A `= <expr>` tail on an identity payload is a field default with
            // no field — the emitted union drops it (PARSE011, same rule as
            // braced payload fields).
            try self.rejectIdentityBranchDefault(type_and_annotation, self.current, 1, branch_name);

            // Identity branches carry the full type string. Suffixes peel
            // here: `[…]` groups are compiler annotations (`u64[\d+]` →
            // "u64" + annotation), `<…>` is the phantom — `T<state>[ann]`.
            var type_str = type_and_annotation;

            var phantom: ?[]const u8 = null;
            var type_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
            type_str = try self.splitTypeSuffixesOwned(type_str, &phantom, &type_annotations, true);

            // Canonical text type — same rule as a braced payload field
            // (parseShape), on the phantom-stripped BASE. Reject the raw Zig
            // slice; `string` is KEPT in the AST as the surface type and
            // lowered to []const u8 only at the Zig emission boundary.
            if (surfaceTypeContainsRawByteSlice(type_str)) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "'[]const u8' is not a Koru tor-payload type. Use 'string' for text — it lowers to []const u8 for Zig",
                    .{},
                );
            }

            // Parse cross-module type reference: module.path:TypeName
            // Handle type prefixes like ?*, *, [], []const that come before the module path
            var module_path: ?[]const u8 = null;
            var actual_type = type_str;
            var type_prefix: []const u8 = "";

            // Strip type prefix before looking for module colon
            const prefixes = [_][]const u8{ "[]const ", "?*const ", "*const ", "[]", "?*", "?", "*" };
            for (prefixes) |prefix| {
                if (std.mem.startsWith(u8, type_str, prefix)) {
                    type_prefix = prefix;
                    type_str = type_str[prefix.len..];
                    break;
                }
            }

            // Parse cross-module type reference
            // Find colon that's NOT inside brackets (to avoid [:0] sentinel syntax)
            const module_colon_idx: ?usize = blk: {
                var bracket_depth: i32 = 0;
                for (type_str, 0..) |c, idx| {
                    if (c == '[') bracket_depth += 1 else if (c == ']') bracket_depth -= 1 else if (c == ':' and bracket_depth == 0) break :blk idx;
                }
                break :blk null;
            };
            if (module_colon_idx) |colon_idx| {
                // Extract module path before the colon
                try self.rejectDottedModuleQualifier(type_str[0..colon_idx], type_str[colon_idx + 1 ..]);
                module_path = try self.allocator.dupe(u8, type_str[0..colon_idx]);
                const base_type = type_str[colon_idx + 1 ..];
                if (type_prefix.len > 0) {
                    actual_type = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ type_prefix, base_type });
                } else {
                    actual_type = try self.allocator.dupe(u8, base_type);
                }
            } else if (type_prefix.len > 0) {
                actual_type = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ type_prefix, type_str });
            } else {
                actual_type = try self.allocator.dupe(u8, type_str);
            }

            // Create identity field with __type_ref convention
            var fields = try self.allocator.alloc(ast.Field, 1);
            fields[0] = ast.Field{
                .name = try self.allocator.dupe(u8, "__type_ref"),
                .type = actual_type,
                .module_path = module_path,
                .phantom = phantom,
                .type_annotations = try type_annotations.toOwnedSlice(self.allocator),
            };

            return ast.Branch{
                .name = try self.allocator.dupe(u8, branch_name),
                .payload = ast.Shape{ .fields = fields },
                .is_optional = is_optional,
                .is_panic = is_panic,
                .kind = branch_kind,
                .resume_type = resume_type,
                .resume_phantom = resume_phantom,
                .resume_arms = resume_arms,
                .annotations = try annotations.toOwnedSlice(self.allocator),
            };
        }

        // Struct branch syntax: | branch { field: Type }
        const branch_name = raw_branch_name orelse blk: {
            const scanned = lexer.trim(branch_start[0..brace_idx.?]);

            try self.rejectSnakeName(scanned, self.current - 1, "branch");

            // Validate branch name is a valid identifier
            if (!isValidIdentifier(scanned)) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "invalid branch name '{s}' - must be a valid identifier",
                    .{scanned},
                );
            }
            break :blk scanned;
        };

        // Parse the payload shape (might be multi-line)
        // Note: parseBranchPayloadShape will advance self.current if multi-line
        var payload = try self.parseBranchPayloadShape(branch_start);
        errdefer payload.deinit(self.allocator);

        // Validate: braces must contain 2+ fields (no empty braces, no single-field braces)
        // Empty braces {} are meaningless - use void events or identity syntax instead
        // Single-field braces { x: T } should use identity syntax: | branch T
        // Exception: wildcards (is_wildcard flag set) are allowed via bare `*`
        // syntax (handled in the identity-path above) — `{ * }` is rejected.
        if (payload.fields.len == 0 and !payload.is_wildcard) {
            return self.fail(
                .PARSE003,
                self.current,
                @intCast(brace_idx.? + 1),
                "empty braces in branch payload - remove braces for void branch or use identity syntax '| {s} Type'",
                .{branch_name},
            );
        }
        // A single-field brace payload (`| ok { c: i32 }`) collapses to identity
        // (`| ok i32`) — but the RIGHT advice depends on branch count, which isn't
        // known here (per-branch parse). A SOLE such branch is a one-variant tag
        // union and should be a bare return `-> i32`, not identity; only with a
        // sibling branch is identity the target. So the check moved to post-parse
        // (the event-decl validation) where the count is known and can point the
        // user at the right form in one hop. Braced-single-field is distinguished
        // from identity there by the field name (identity carries __type_ref).

        // Find the closing brace position
        const close_brace_idx = blk: {
            var depth: i32 = 0;
            var idx: usize = brace_idx.?;
            while (idx < branch_start.len) : (idx += 1) {
                if (branch_start[idx] == '{') {
                    depth += 1;
                } else if (branch_start[idx] == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        break :blk idx;
                    }
                }
            }
            break :blk null;
        };

        if (close_brace_idx) |close_idx| {
            // Single-line shape - check for annotations after }
            const after_brace = lexer.trim(branch_start[close_idx + 1 ..]);
            _ = try self.collectBracketAnnotations(after_brace, self.current, close_idx + 1, "branch", &annotations);
        }

        return ast.Branch{
            .name = try self.allocator.dupe(u8, branch_name),
            .payload = payload,
            .is_optional = is_optional,
            .is_panic = is_panic,
            .kind = branch_kind,
            .resume_type = resume_type,
            .resume_phantom = resume_phantom,
            .resume_arms = resume_arms,
            .annotations = try annotations.toOwnedSlice(self.allocator),
        };
    }

    /// Split fields on commas, but respect bracket boundaries
    /// e.g., "a: Type[x,y], b: Other" -> ["a: Type[x,y]", "b: Other"]
    /// Check if a string is a valid identifier (letters, numbers, underscores, no leading digit)
    /// A dotted path of valid identifiers (`entity.hp`). Projection-style
    /// destructures (std/store query blocks, ruling 6) carry these; the
    /// parser accepts the shape and consumers judge the semantics
    /// (maximalist-parser tenet — a dotted name that reaches a consumer
    /// with no path semantics is that consumer's diagnostic to raise).
    fn isValidDottedName(name: []const u8) bool {
        var it = std.mem.splitScalar(u8, name, '.');
        var segments: usize = 0;
        while (it.next()) |seg| {
            if (!isValidIdentifier(seg)) return false;
            segments += 1;
        }
        return segments >= 2;
    }

    fn isValidIdentifier(name: []const u8) bool {
        if (name.len == 0) return false;

        // First character must be letter or underscore
        const first = name[0];
        if (!std.ascii.isAlphabetic(first) and first != '_') return false;

        // Rest can be letters, numbers, underscores, or kebab `-` (a legal
        // name-char; mangles to `_` on emit). First char stays letter/`_`.
        for (name[1..]) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
        }

        return true;
    }

    /// Split a call's argument list, reporting an unbalanced ')'/']' as a
    /// source-located parse error instead of letting it propagate as an opaque
    /// failure. `lexer.parseArgs` detects the imbalance (it owns the depth
    /// tracking); this is where we have `self.reporter` and `self.current` to
    /// point the diagnostic at the user's call site.
    fn parseArgsReported(self: *Parser, args_str: []const u8) ![]lexer.ArgPair {
        return lexer.parseArgs(self.allocator, args_str) catch |err| switch (err) {
            error.UnbalancedArgs => {
                return self.fail(
                    .PARSE004,
                    self.current,
                    1,
                    "unbalanced ')' or ']' in arguments — closing delimiter has no matching opener",
                    .{},
                );
            },
            error.LooseCallParens => {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "call parens hug their arguments — write 'f(x)', not 'f( x' or 'f(x )'",
                    .{},
                );
            },
            error.FileSourceInArgs => {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "'@\"path\"' is a file-source closure — it rides at step level (`name @\"path\"`), never inside an argument list",
                    .{},
                );
            },
            else => return err,
        };
    }

    fn splitFieldsRespectingBrackets(self: *Parser, content: []const u8) !std.ArrayList([]const u8) {
        var result = try std.ArrayList([]const u8).initCapacity(self.allocator, 8);
        errdefer result.deinit(self.allocator);

        var bracket_depth: i32 = 0;
        var paren_depth: i32 = 0;
        var brace_depth: i32 = 0;
        var field_start: usize = 0;
        var i: usize = 0;

        while (i < content.len) : (i += 1) {
            const ch = content[i];

            // `{`/`}` nest too — an inline record field type (`user:
            // { x: i64 }`, legal since record returns take the same shape)
            // carries a top-level-looking comma that must not split.
            if (ch == '{') {
                brace_depth += 1;
            } else if (ch == '}') {
                brace_depth -= 1;
            } else if (ch == '[') {
                bracket_depth += 1;
            } else if (ch == ']') {
                bracket_depth -= 1;
                // A closing ']' with no matching '[' drives the depth negative.
                // Left unchecked, the `bracket_depth == 0` gate below stops
                // recognizing top-level commas, silently collapsing the fields
                // and producing a misleading "single field in braces" error.
                // Reject the real cause loudly at the earliest layer.
                if (bracket_depth < 0) {
                    return self.fail(
                        .PARSE004,
                        self.current,
                        1,
                        "unbalanced ']' in payload shape — closing bracket has no matching '['",
                        .{},
                    );
                }
            } else if (ch == '(') {
                paren_depth += 1;
            } else if (ch == ')') {
                paren_depth -= 1;
                if (paren_depth < 0) {
                    return self.fail(
                        .PARSE004,
                        self.current,
                        1,
                        "unbalanced ')' in payload shape — closing paren has no matching '('",
                        .{},
                    );
                }
            } else if (ch == ',' and bracket_depth == 0 and paren_depth == 0 and brace_depth == 0) {
                // Found a field separator at top level (outside all brackets and parens)
                const field = lexer.trim(content[field_start..i]);
                if (field.len > 0) {
                    try result.append(self.allocator, field);
                }
                field_start = i + 1;
            }
        }

        // Don't forget the last field
        if (field_start < content.len) {
            const field = lexer.trim(content[field_start..]);
            if (field.len > 0) {
                try result.append(self.allocator, field);
            }
        }

        return result;
    }

    fn parseShape(self: *Parser, content: []const u8) !ast.Shape {
        var fields = try std.ArrayList(ast.Field).initCapacity(self.allocator, 8);
        errdefer {
            for (fields.items) |*field| {
                field.deinit(self.allocator);
            }
            fields.deinit(self.allocator);
        }

        if (content.len == 0) {
            // Empty shape - no bindable payload
            return ast.Shape{ .fields = try fields.toOwnedSlice(self.allocator) };
        }

        // Reject `{ * }` — the wildcard syntax is bare `*`, not braces around `*`.
        if (std.mem.eql(u8, lexer.trim(content), "*")) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "wildcard payload is bare '*' — write '| branch *' instead of '| branch {{ * }}'",
                .{},
            );
        }

        // Parse fields: name: type, name: type, ...
        // BUT respect brackets - don't split on commas inside []
        var field_strings = try self.splitFieldsRespectingBrackets(content);
        defer field_strings.deinit(self.allocator);

        for (field_strings.items) |field_str| {
            const trimmed_field = lexer.trim(field_str);
            if (trimmed_field.len == 0) continue;

            // Skip comment-only fields (from inline comments like "x: i32,  // comment")
            if (std.mem.startsWith(u8, trimmed_field, "//")) continue;

            const colon_idx = std.mem.indexOf(u8, trimmed_field, ":") orelse {
                try self.reporter.addError(
                    .PARSE003,
                    self.current,
                    1,
                    "field missing type annotation",
                    .{},
                );
                continue;
            };

            const field_name = lexer.trim(trimmed_field[0..colon_idx]);

            // A nameless entry (`: i32`) otherwise mints a field named "" —
            // the shape keeps it, emission splices it, and the call site gets
            // blamed for a parameter `''` that exists in no source (210_284).
            if (field_name.len == 0) {
                return self.fail(.PARSE003, self.current, 1, "malformed field '{s}' — a field carries no name; write 'name: type'", .{trimmed_field});
            }

            // Validate field name is a valid identifier (starts with letter/underscore)
            if (field_name.len > 0) {
                const first_char = field_name[0];
                if (first_char >= '0' and first_char <= '9') {
                    try self.reporter.addError(
                        .PARSE003,
                        self.current,
                        1,
                        "field name cannot start with a digit",
                        .{},
                    );
                    continue;
                }
            }

            var field_type = lexer.trim(trimmed_field[colon_idx + 1 ..]);

            // Missing comma between shape fields: `{ x: i32, y: i32 z: i32 }`
            // reads `y`'s type as `i32 z: i32` — the fused tail reaches the
            // module-colon split below as a phantom qualifier and the field
            // vanishes, emitting `y: @"koru_i32 z". i32` — a Zig error on a
            // name the author never wrote (210_280/281). The shared boundary
            // detector (whitespace + `ident:` at depth 0, type prefixes
            // `const`/`*`/`?`/`]` exempt) is the one the branch-constructor
            // field parser and the record-type validators already run.
            if (struct_literal.fusedFieldLine(field_type)) |fused| {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "missing comma — '{s}' began a new field but was read as part of '{s}'s type; separate fields with commas",
                    .{ fused, field_name },
                );
            }

            // Split the `= <expr>` DEFAULT off the type before anything reads
            // the type. Zig type syntax contains no top-level `=`, so the first
            // one outside brackets is unambiguously the separator; `==`/`!=`/
            // `<=`/`>=` inside a default value all sit after it.
            //
            // Leaving it attached is what shipped: `field.type` came out as
            // `"i32 = 5"`, which the emitter pasted verbatim into the generated
            // Zig `Input` struct — so Zig applied the default and the surface
            // looked implemented, while every Koru pass that reads `field.type`
            // was handed a string that is not a type (400_185, 400_186).
            var field_default: ?[]const u8 = null;
            const split = struct_literal.splitTypeDefault(field_type);
            if (split.default) |d| field_default = try self.allocator.dupe(u8, d);
            field_type = split.type;

            // A typeless field (`y: ` or `y: = 5`) otherwise emits `y: ,`
            // into the Input struct — Zig's "expected type expression" on a
            // file the author never opened (210_283).
            if (field_type.len == 0) {
                return self.fail(.PARSE003, self.current, 1, "malformed field '{s}' — field '{s}' carries no type; write 'name: type'", .{ trimmed_field, field_name });
            }

            // An inline record field type (`user: { x: i64 }`) is the one
            // type surface whose interior the emitter re-parses — writeFieldType
            // lowers it through struct_literal.parseFields. Refuse a malformed
            // record here, at the field's line, so emission can treat a
            // parseFields failure on a `{`-type as a broken parser contract.
            if (std.mem.startsWith(u8, field_type, "{")) {
                _ = struct_literal.parseFields(self.allocator, field_type) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    const detail = struct_literal.describeErrorIn(self.allocator, err, field_type);
                    return self.fail(.PARSE003, self.current, 1, "malformed inline record field type '{s}' — {s}", .{ field_type, detail });
                };
            }

            // Check for special types: Source, File, EmbedFile, Expression, and InvocationMeta
            // Source can have scope type: Source<HTML>, Source<SQL>, etc.
            // Expression captures Zig expressions verbatim as strings
            // InvocationMeta provides call site metadata for comptime introspection
            var is_source = false;
            var is_file = false;
            var is_embed_file = false;
            var is_expression = false;
            var is_invocation_meta = false;
            if (std.mem.eql(u8, field_type, "Source") or std.mem.startsWith(u8, field_type, "Source<") or
                std.mem.startsWith(u8, field_type, "Source[") or
                std.mem.eql(u8, field_type, "?Source") or std.mem.startsWith(u8, field_type, "?Source<") or
                std.mem.startsWith(u8, field_type, "?Source["))
            {
                // `source: ?Source` is the blockless-declaring form: the block
                // binds when present and the handler still fires without one —
                // opt-in, declared on the param, same rule `?Expression`
                // follows for positionals (698_010).
                is_source = true;
            } else if (std.mem.eql(u8, field_type, "Expression") or std.mem.startsWith(u8, field_type, "Expression<") or
                std.mem.eql(u8, field_type, "?Expression") or std.mem.startsWith(u8, field_type, "?Expression<"))
            {
                is_expression = true;
            } else if (std.mem.eql(u8, field_type, "File")) {
                is_file = true;
            } else if (std.mem.eql(u8, field_type, "EmbedFile")) {
                is_embed_file = true;
            } else if (std.mem.eql(u8, field_type, "InvocationMeta")) {
                is_invocation_meta = true;
            }

            // `expr: ?Expression` is LEGAL, and the corpus is why.
            //
            // It was ruled nonsensical on 2026-08-02 and a refusal was written
            // here, on the argument that `expr` is a syntactic role rather than
            // a parameter and that optionality on it is unreachable — there is
            // no syntax for "skip the positional but keep the later ones", so
            // the only call it could enable is the bare `f()`.
            //
            // The argument is wrong, and `std/kernel:pairwise` is the
            // counterexample: `expr` is its ONLY positional, so "omit it
            // entirely" is an ordinary call and not a gap to skip over. It
            // reads `expr != null` to tell `pairwise { … }` (iterate every
            // pair) from `pairwise(0..n) { … }` (an explicit outer range), and
            // both forms are green in 390. The refusal turned 18 kernel tests
            // red instantly, which is the corpus answering the design question.
            //
            // So `expr` is required-or-optional exactly like any other input.
            // The magic is only in WHICH argument fills it (the first
            // positional), never in whether it must be there. A REQUIRED `expr`
            // with no positional at the call site is KORU080's business, and
            // that is the wall that was actually missing (400_183/184/187).

            // Type suffixes: trailing `[…]` groups are compiler annotations —
            // opaque, any content, peeled unconditionally (`Type[text]`,
            // `u64[\d+]`). Trailing `<…>` is the phantom — peeled for every
            // field kind but File/EmbedFile/Expression, whose `<T>` tail is
            // part of their own spelling, not obligation state. Stacking is
            // `Type<phantom>[ann]` — annotations outermost.
            var phantom: ?[]const u8 = null;
            var type_annotations = try std.ArrayList([]const u8).initCapacity(self.allocator, 2);
            field_type = try self.splitTypeSuffixesOwned(
                field_type,
                &phantom,
                &type_annotations,
                !(is_file or is_embed_file or is_expression),
            );

            // Canonical text type, checked on the phantom-stripped BASE so
            // `[]const u8` and `[]const u8<!tag>` are both caught: the raw Zig
            // slice is not a Koru surface spelling in a payload position. Steer
            // to `string`. `string` itself is KEPT in the AST as the surface
            // type — it survives the whole pipeline (printer/round-trip stay
            // faithful) and is lowered to []const u8 only at the Zig emission
            // boundary. Holds in .k AND .kz.
            if (surfaceTypeContainsRawByteSlice(field_type)) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "'[]const u8' is not a Koru tor-payload type. Use 'string' for text — it lowers to []const u8 for Zig",
                    .{},
                );
            }

            // Check for cross-module type reference: module.path:TypeName
            // Handle type prefixes like ?*, *, [], []const that come before the module path
            var module_path: ?[]const u8 = null;
            var type_prefix: []const u8 = "";

            // Strip type prefix before looking for module colon
            // Order matters - check longer prefixes first
            const prefixes = [_][]const u8{ "[]const ", "?*const ", "*const ", "[]", "?*", "?", "*" };
            for (prefixes) |prefix| {
                if (std.mem.startsWith(u8, field_type, prefix)) {
                    type_prefix = prefix;
                    field_type = field_type[prefix.len..];
                    break;
                }
            }

            // Count colons - should be 0 (local type) or 1 (cross-module type).
            // Colons inside `{ ... }` are an inline record's field separators,
            // not module qualifiers — only a depth-0 colon can split
            // `module.path:Type`.
            var colon_count: usize = 0;
            var module_colon_idx: ?usize = null;
            {
                var depth: i32 = 0;
                for (field_type, 0..) |c, i| {
                    if (c == '{') depth += 1;
                    if (c == '}') depth -= 1;
                    if (c == ':' and depth == 0) {
                        colon_count += 1;
                        if (module_colon_idx == null) module_colon_idx = i;
                    }
                }
            }
            if (colon_count > 1) {
                // Multiple colons are ambiguous - which is the module boundary?
                return self.fail(.PARSE003, self.current, 1, "Multiple colons in type reference '{s}' - expected format 'module.path:Type' or just 'Type'", .{field_type});
            }

            // Parse cross-module type reference and build owned type string
            const owned_type: []const u8 = blk: {
                if (module_colon_idx) |mc| {
                    try self.rejectDottedModuleQualifier(field_type[0..mc], field_type[mc + 1 ..]);
                    module_path = try self.allocator.dupe(u8, field_type[0..mc]);
                    const base_type = field_type[mc + 1 ..];
                    if (type_prefix.len > 0) {
                        break :blk try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ type_prefix, base_type });
                    } else {
                        break :blk try self.allocator.dupe(u8, base_type);
                    }
                }
                if (type_prefix.len > 0) {
                    break :blk try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ type_prefix, field_type });
                }
                break :blk try self.allocator.dupe(u8, field_type);
            };

            const field = ast.Field{
                .name = try self.allocator.dupe(u8, field_name),
                .type = owned_type,
                .module_path = module_path,
                .phantom = phantom,
                .type_annotations = try type_annotations.toOwnedSlice(self.allocator),
                .is_source = is_source,
                .is_file = is_file,
                .is_embed_file = is_embed_file,
                .is_expression = is_expression,
                .is_invocation_meta = is_invocation_meta,
                .default = field_default,
            };

            try fields.append(self.allocator, field);
        }

        return ast.Shape{ .fields = try fields.toOwnedSlice(self.allocator) };
    }

    // isValidBranchConstructorValue removed — replaced by expression parser
    // structural validation (containsFunctionCall check) at the call site.

    fn parseLabelAnchor(self: *Parser) !ast.Item {
        const line = self.lines[self.current];
        const trimmed = lexer.trim(line);
        const after_hash = lexer.trim(trimmed[2..]); // Skip ~#

        // Check if this is a standalone label (~#name) or pre-invocation (~#name event)
        const space_idx = std.mem.indexOf(u8, after_hash, " ");

        if (space_idx) |idx| {
            // Pre-invocation label: ~#name event(args)
            const label_name = after_hash[0..idx];
            const event_part = lexer.trim(after_hash[idx + 1 ..]);

            // The name must be one a jump can spell — extractLabel takes only
            // identifier chars, so `#done(r: {…})` declaring `done(r:` would
            // mint a label nothing can name, and the jump site eats the
            // "unknown label" blame for the declaration's fault.
            if (!isValidIdentifier(label_name)) {
                return self.fail(
                    .PARSE003,
                    self.current + 1,
                    1,
                    "malformed label declaration '#{s}' — a label name is an identifier; arguments belong on the @jump, not the anchor",
                    .{label_name},
                );
            }

            // Parse the event invocation
            const invocation = try self.parseEventInvocation(event_part);

            // `~#loop head(): v |> next() ...` — an inline `|>` tail on the
            // label-declaring line is the chain, not part of the head.
            // parseEventInvocation captures the head only; route the tail
            // through parseInlineContinuation like the plain flow path does,
            // or every step after the head is silently dropped (370_020: the
            // `use`/`close`/`@loop` chain vanished before any checker saw it).
            const head_line_idx = self.current;
            self.current += 1;
            const continuations = if (hasTopLevelChainPipe(event_part))
                try self.parseInlineContinuation(event_part, lexer.getIndent(line), head_line_idx)
            else
                try self.parseContinuations(lexer.getIndent(line));

            return .{ .flow = ast.Flow{
                .body = ast.rootSite(invocation, continuations, self.getLineLocation(head_line_idx, lexer.getIndent(line))),
                .pre_label = try self.allocator.dupe(u8, label_name),
                .super_shape = null,
                .location = self.getLineLocation(head_line_idx, lexer.getIndent(line)),
                .module = try self.allocator.dupe(u8, self.module_name),
            } };
        } else {
            // Standalone label: ~#name — same gate as the pre-invocation
            // spelling: the name must be one a jump can spell.
            if (!isValidIdentifier(after_hash)) {
                return self.fail(
                    .PARSE003,
                    self.current + 1,
                    1,
                    "malformed label declaration '#{s}' — a label name is an identifier; arguments belong on the @jump, not the anchor",
                    .{after_hash},
                );
            }
            self.current += 1;
            const continuations = try self.parseContinuations(lexer.getIndent(line));

            return .{ .label_decl = ast.LabelDecl{
                .name = try self.allocator.dupe(u8, after_hash),
                .continuations = continuations,
            } };
        }
    }

    fn parseLabelDecl(self: *Parser) !ast.LabelDecl {
        const line = self.lines[self.current];
        self.current += 1;

        // Parse: ~@name
        const after_at = lexer.afterPrefix(line, "~@") orelse {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed label declaration",
                .{},
            );
        };

        const name = lexer.trim(after_at);
        if (name.len == 0) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed label declaration",
                .{},
            );
        }
        // Same gate as `#`: the declared name must be one a `@name` jump can
        // spell, or the declaration mints a label that is unreachable by
        // construction (and the jump site takes the "unknown label" blame).
        if (!isValidIdentifier(name)) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "malformed label declaration '@{s}' — a label name is an identifier; arguments belong on the @jump, not the declaration",
                .{name},
            );
        }
        const continuations = try self.parseContinuations(lexer.getIndent(line));

        return ast.LabelDecl{
            .name = try self.allocator.dupe(u8, name),
            .continuations = continuations,
        };
    }

    /// Parse a `part <tag>` declaration (after the `part ` prefix has been
    /// stripped). The tag is a single kebab name: `_` is refused (KORU034,
    /// rule G4 — 010_053), and `.` / `/` / whitespace are refused (KORU203) —
    /// a tag is one stem segment, and any richer spelling would break the
    /// flat `stem.<tag>.<ext>` join or blur into the module system parts
    /// deliberately are not.
    fn parsePartDecl(self: *Parser, tag: []const u8) !void {
        const trimmed = lexer.trim(tag);
        if (trimmed.len == 0) {
            return self.fail(
                .KORU203,
                self.current + 1,
                1,
                "part tag is empty — `part <tag>` names the sibling files `stem.<tag>.k*` that join this module",
                .{},
            );
        }
        // `_` is not a legal Koru name char (rule G4).
        try self.rejectSnakeName(trimmed, self.current, "part tag");
        // `.` / `/` / whitespace would escape the single-segment stem join.
        if (std.mem.indexOfAny(u8, trimmed, "./ \t") != null) {
            return self.fail(
                .KORU203,
                self.current + 1,
                1,
                "part tag '{s}' must be a single kebab name — no '.', '/', or whitespace (the tag joins 'stem.<tag>.k*')",
                .{trimmed},
            );
        }
        // The loader merges facets with different preludes and reports
        // part errors without this parser's source offset.
        var location = self.getCurrentLocation();
        location.line = self.reporter.userLineIn(location);
        try self.parts.append(self.allocator, .{
            .tag = try self.allocator.dupe(u8, trimmed),
            .location = location,
        });
    }

    fn parseImportDecl(self: *Parser) !ast.ImportDecl {
        const line = self.lines[self.current];
        // Capture the decl's start BEFORE the cursor consumes the body —
        // getCurrentLocation() at build time names the line AFTER the decl,
        // and parseAndRegisterImport moves the cursor further still.
        const decl_line_index = self.current;
        self.current += 1;

        // Reached via `~import ...` in host-embedded files, or after `.k` synthesizes
        // the leading `~` on bare `import ...`.
        const t = lexer.trim(line);
        const after_tilde = if (lexer.startsWith(t, "~")) lexer.trim(t[1..]) else t;

        // Skip the "import " part
        const after_import = if (lexer.startsWith(after_tilde, "import "))
            lexer.trim(after_tilde[7..])
        else {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "invalid import syntax",
                .{},
            );
        };

        // Bare `import` in `.kz` is rejected at the line level in parse() before
        // we get here. A `~` prefix reaching here is normal (~import, ~[flag]import,
        // or `.k` internal synthesis).

        // Extract the path — bare identifier-path only. Quotes are the old form.
        // Strip a trailing `//` end-of-line comment first: an import path uses
        // single-slash separators and never contains `//`, so the first `//`
        // marks a comment (e.g. `~import std/io  // note`).
        var path: []const u8 = undefined;
        const path_str = if (std.mem.indexOf(u8, after_import, "//")) |ci|
            lexer.trim(after_import[0..ci])
        else
            after_import;
        if (lexer.startsWith(path_str, "\"") or lexer.startsWith(path_str, "'")) {
            // An import path is an identifier-path, not a string.
            const stripped = std.mem.trim(u8, path_str, "\"'");
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "imports take a bare path, not a string: write `~import {s}` (no quotes)",
                .{stripped},
            );
        } else {
            // Unquoted path (for simplicity)
            path = path_str;
        }

        // Validate import path
        // 1. Forbid ../ for security and simplicity (only allowed in koru.json)
        // 1. Forbid ../ for security and simplicity
        if (std.mem.indexOf(u8, path, "../") != null) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "import paths cannot contain '../' - declare an alias for the directory instead: {s}std/compiler:paths {{ name: ../path }}",
                .{self.tilde()},
            );
        }

        // Extract the alias (first segment)
        const slash_pos = std.mem.indexOf(u8, path, "/");
        const alias_end = slash_pos orelse path.len;
        const alias = path[0..alias_end];

        // 2. Require path to start with a valid alias name (valid identifier)
        const is_valid_alias = blk: {
            if (alias.len == 0) break :blk false;
            const first = alias[0];
            if (!std.ascii.isAlphabetic(first) and first != '_') break :blk false;
            for (alias[1..]) |c| {
                if (!std.ascii.isAlphanumeric(c) and c != '_') break :blk false;
            }
            break :blk true;
        };

        if (!is_valid_alias) {
            return self.fail(
                .PARSE003,
                self.current,
                1,
                "import paths must start with an alias (e.g., 'std/io', 'src/helper') - declare one with {s}std/compiler:paths {{ name: ./path }}",
                .{self.tilde()},
            );
        }

        // 3. Enforce maximum import depth: alias/a/b (2 segments max)
        if (slash_pos) |first_slash| {
            const path_after_alias = path[first_slash + 1 ..];
            var segment_count: usize = 1; // Count the first segment
            var i: usize = 0;
            while (i < path_after_alias.len) : (i += 1) {
                if (path_after_alias[i] == '/') {
                    segment_count += 1;
                }
            }

            if (segment_count > 2) {
                return self.fail(
                    .PARSE003,
                    self.current,
                    1,
                    "import path too deep: '{s}' has {d} segments after alias (max: 2)\n" ++
                        "  To fix: declare a new alias in the entry file, e.g.:\n" ++
                        "    {s}std/compiler:paths {{ mylib: ./path/to/lib }}\n" ++
                        "  Then use: {s}import mylib/... (Suggested: extract '{s}' as its own alias)",
                    .{ path, segment_count, self.tilde(), self.tilde(), alias },
                );
            }
        }

        // Derive namespace from import path
        // For alias/path imports: convert / to . (e.g., "std/build" -> "std.build")
        const final_name = blk: {
            var namespace = try std.ArrayList(u8).initCapacity(self.allocator, path.len);
            defer namespace.deinit(self.allocator);

            for (path) |c| {
                if (c == '/') {
                    try namespace.append(self.allocator, '.');
                } else {
                    try namespace.append(self.allocator, c);
                }
            }

            // Strip Koru extension if present
            var result = try namespace.toOwnedSlice(self.allocator);
            if (file_types.koruExtensionOf(result)) |ext| {
                const trimmed = result[0 .. result.len - ext.len];
                const final = try self.allocator.dupe(u8, trimmed);
                self.allocator.free(result);
                break :blk final;
            }
            break :blk result;
        };

        // Parse the imported file to populate registry with public events
        // We use final_name which is the full dotted namespace (e.g., "std.compiler")
        try self.parseAndRegisterImport(path, final_name);

        return ast.ImportDecl{
            .path = try self.allocator.dupe(u8, path),
            .local_name = final_name,
            .location = self.getLineLocation(decl_line_index, lexer.getIndent(line)),
            .module = try self.allocator.dupe(u8, self.module_name),
        };
    }

    fn parseAndRegisterImport(self: *Parser, import_path: []const u8, namespace: []const u8) anyerror!void {
        // If no resolver is available (help text parsing), skip import resolution
        const resolver = self.resolver orelse {
            log_debug("Parser: No resolver available, skipping import resolution for: {s}\n", .{import_path});
            return;
        };

        // NOTE: Auto-import of parent modules (e.g., importing std/io.kz when importing
        // std/io/file) is handled by queueParentImports() in import_pipeline.zig.

        // Use ModuleResolver to resolve the import path
        var result = resolver.resolveBoth(import_path, self.reporter.file_name) catch |err| {
            if (err == error.ModuleNotFound) {
                try errors.moduleNotFound(&self.reporter, self.current, 1, import_path);
            } else if (err == error.UnknownImportAlias) {
                const slash_pos = std.mem.indexOf(u8, import_path, "/");
                const alias_end = slash_pos orelse import_path.len;
                const alias = import_path[0..alias_end];
                try self.reporter.addErrorWithHint(
                    .PARSE003,
                    self.current,
                    1,
                    "unknown import alias: '{s}'",
                    .{alias},
                    "declare the alias in the entry file, e.g. {s}std/compiler:paths {{ {s}: ./path }}",
                    .{ self.tilde(), alias },
                );
            }
            return err;
        };
        defer result.deinit(resolver.allocator); // CRITICAL: Use resolver's allocator, not parser's!

        // Process directory imports (if directory was found)
        if (result.dir_path) |dir_path| {
            // Enumerate all .kz files in the directory
            const files = try resolver.enumerateDirectory(dir_path);
            defer {
                // CRITICAL: Use resolver's allocator (GPA), not parser's allocator (arena)!
                for (files) |file| resolver.allocator.free(file);
                resolver.allocator.free(files);
            }

            for (files) |file_path| {
                // Extract filename without Koru extension for namespace
                const basename = std.fs.path.basename(file_path);
                const file_name = if (file_types.koruExtensionOf(basename)) |ext|
                    basename[0 .. basename.len - ext.len]
                else
                    basename;

                // Combined namespace: namespace.filename
                var combined_namespace_buf: [256]u8 = undefined;
                const combined_namespace = try std.fmt.bufPrint(&combined_namespace_buf, "{s}.{s}", .{ namespace, file_name });

                // Parse and register this file
                try self.parseAndRegisterSingleFile(file_path, combined_namespace);
            }
        }

        // Process file import (if file was found)
        if (result.file_path) |file_path| {
            try self.parseAndRegisterSingleFile(file_path, namespace);

            // Phase 2.1: also parse companion files sharing the stem
            // (e.g. `contract.k` alongside `contract.kz`). The resolver
            // returns only the first-hit; the contract file gets dropped
            // unless we look for its siblings explicitly.
            const companions = try module_resolver_mod.findCompanionFiles(resolver.allocator, file_path);
            defer {
                for (companions) |c| resolver.allocator.free(c);
                resolver.allocator.free(companions);
            }
            for (companions) |companion_path| {
                try self.parseAndRegisterSingleFile(companion_path, namespace);
            }
        }
    }

    fn parseAndRegisterSingleFile(self: *Parser, file_path: []const u8, namespace: []const u8) anyerror!void {
        const resolver = self.resolver orelse return;

        // Check for circular import - if this file is already being parsed, skip it
        // The events will be registered when the original parse completes
        if (resolver.isBeingParsed(file_path)) {
            log_debug("CIRCULAR IMPORT: Skipping '{s}' (already being parsed)\n", .{file_path});
            return;
        }

        // Mark this file as being parsed
        try resolver.markParsing(file_path);
        defer resolver.unmarkParsing(file_path);

        // Read the file
        const file = std.fs.cwd().openFile(file_path, .{}) catch |err| {
            return self.fail(.PARSE003, self.current, 1, "failed to open import file '{s}': {s}", .{ file_path, @errorName(err) });
        };
        defer file.close();

        const source = file.readToEndAlloc(self.allocator, 10 * 1024 * 1024) catch |err| {
            return self.fail(.PARSE003, self.current, 1, "failed to read import file '{s}': {s}", .{ file_path, @errorName(err) });
        };
        defer self.allocator.free(source);

        // Parse the imported file — inherit compiler_flags so nested gated
        // imports (e.g. `[profile]import` one module down) see the same
        // provider chain as the entry file (310_113).
        var import_parser = try Parser.init(self.allocator, source, file_path, self.compiler_flags, self.resolver);
        import_parser.report_gates = self.report_gates;
        defer import_parser.deinit();

        // Parse import - propagate errors with context
        // NOTE: We intentionally don't call import_result.deinit() because we're storing
        // pointers to its EventTypes in our registry. Those need to stay alive.
        var import_result = import_parser.parse() catch |err| {
            // Surface the inner parser's errors before propagating
            if (import_parser.reporter.hasErrors()) {
                // The canonical sink. This site used to hand-roll one with
                // `bufPrint(...) catch return`, which truncated an imported
                // file's diagnostic mid-sentence and said nothing about it.
                import_parser.reporter.printErrors(errors.FileSink.stderr()) catch {};
            }
            return err;
        };

        // Register all public events from the imported file with namespace prefix
        var event_iter = import_result.registry.events.iterator();
        while (event_iter.next()) |entry| {
            const event_path = entry.key_ptr.*;
            const event_type = entry.value_ptr.*;

            // Only register public events
            if (event_type.is_public) {
                // Register with FULL namespace (e.g., "std.compiler:requires")
                const namespaced_path = try std.fmt.allocPrint(self.allocator, "{s}:{s}", .{ namespace, event_path });
                try self.registry.events.put(namespaced_path, event_type);
            }
        }
    }
};

test "flagRefs finds every {{ flag:name }} in a declared path" {
    const MR = module_resolver_mod.ModuleResolver;
    var buf: [8][]const u8 = undefined;

    const none = MR.flagRefs("./lib/helpers", &buf);
    try std.testing.expectEqual(@as(usize, 0), none.len);

    const one = MR.flagRefs("{{ flag:target }}/toolkit", &buf);
    try std.testing.expectEqual(@as(usize, 1), one.len);
    try std.testing.expectEqualStrings("target", one[0]);

    // Two distinct references in one path: the reason this loops rather than
    // substituting a single known string once, the way ENTRY and KORU_HOME do.
    const two = MR.flagRefs("{{ flag:root }}/x/{{ flag:arch }}", &buf);
    try std.testing.expectEqual(@as(usize, 2), two.len);
    try std.testing.expectEqualStrings("root", two[0]);
    try std.testing.expectEqualStrings("arch", two[1]);

    // An unterminated reference is not a reference. It stays in the path and
    // fails resolution loudly rather than being read as a flag named `target`.
    const unterminated = MR.flagRefs("{{ flag:target/toolkit", &buf);
    try std.testing.expectEqual(@as(usize, 0), unterminated.len);
}

test "flagValueIn reads only flags that carry a value" {
    const MR = module_resolver_mod.ModuleResolver;
    const flags = [_][]const u8{ "ccp", "target=wasm32", "auto-discharge=disable" };

    try std.testing.expectEqualStrings("wasm32", MR.flagValueIn(&flags, "target").?);
    try std.testing.expectEqualStrings("disable", MR.flagValueIn(&flags, "auto-discharge").?);

    // A bare flag carries nothing to substitute, so it cannot fill a segment —
    // it must read as absent, not as an empty path.
    try std.testing.expect(MR.flagValueIn(&flags, "ccp") == null);
    try std.testing.expect(MR.flagValueIn(&flags, "never-supplied") == null);
}

// Parser tests - Verifying that parser produces clean AST without validation

test "parser produces AST from simple event" {
    const allocator = std.testing.allocator;

    // Single unnamed output is the bare-return form `-> i32`; a lone
    // payload-carrying branch (`| done i32`) is the retired single-variant
    // spelling PARSE003 now rejects. branches[] is empty; the output lives on
    // return_type.
    const source =
        \\~tor compute { x: i32 } -> i32
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    // Verify we got an AST
    try std.testing.expect(parse_result.source_file.items.len == 1);

    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .event_decl);

    const event = item.event_decl;
    try std.testing.expectEqualStrings(event.path.segments[0], "compute");
    try std.testing.expect(event.input.fields.len == 1);
    try std.testing.expectEqualStrings(event.input.fields[0].name, "x");
    try std.testing.expect(event.branches.len == 0);
}

test "parser handles flow with continuation" {
    const allocator = std.testing.allocator;

    const source =
        \\~hello()
        \\| greeting g -> ~print(g.message)
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 1);

    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .flow);

    const flow = item.flow;
    try std.testing.expectEqualStrings(flow.inv().path.segments[0], "hello");
    try std.testing.expect(flow.body.continuations.len == 1);

    const cont = flow.body.continuations[0];
    try std.testing.expectEqualStrings(cont.branch, "greeting");
    try std.testing.expect(cont.binding != null);
    try std.testing.expectEqualStrings(cont.binding.?, "g");
}

test "parser handles proc declaration" {
    const allocator = std.testing.allocator;

    const source =
        \\~proc compute {
        \\    return .done{ .result = x + y };
        \\}
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 1);

    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .proc_decl);

    const proc = item.proc_decl;
    try std.testing.expectEqualStrings(proc.path.segments[0], "compute");
    // ProcDecl only stores the body as opaque Zig code
    try std.testing.expect(proc.body.text.len > 0);
}

test "parser handles complex nested proc body extraction" {
    const allocator = std.testing.allocator;

    // Test with complex nested braces, including strings with braces
    const source =
        \\~[raw]proc complex.test {
        \\    const str1 = "test { brace }";
        \\    if (condition) {
        \\        for (items) |item| {
        \\            switch (item) {
        \\                .foo => {
        \\                    const nested = "another { nested } brace";
        \\                    if (true) {
        \\                        doSomething();
        \\                    }
        \\                },
        \\                else => {},
        \\            }
        \\        }
        \\    }
        \\    return result;
        \\}
        \\~something.after.proc()
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    // Should have 2 items: the proc and the flow after
    try std.testing.expect(parse_result.source_file.items.len == 2);

    const proc_item = parse_result.source_file.items[0];
    try std.testing.expect(proc_item == .proc_decl);

    const proc = proc_item.proc_decl;
    try std.testing.expectEqualStrings(proc.path.segments[0], "complex");
    try std.testing.expectEqualStrings(proc.path.segments[1], "test");

    // The body should contain all the nested code
    try std.testing.expect(std.mem.indexOf(u8, proc.body.text, "const str1") != null);
    try std.testing.expect(std.mem.indexOf(u8, proc.body.text, "return result") != null);

    // Make sure the flow after the proc was parsed
    const flow_item = parse_result.source_file.items[1];
    try std.testing.expect(flow_item == .flow);
    try std.testing.expectEqualStrings(flow_item.flow.inv().path.segments[0], "something");
}

test "parser handles import statement" {
    const allocator = std.testing.allocator;

    const source =
        \\~import std/array
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 1);

    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .import_decl);

    const import = item.import_decl;
    try std.testing.expectEqualStrings(import.path, "std/array");
    try std.testing.expectEqualStrings(import.local_name.?, "std.array");
}

test "parser handles empty file" {
    const allocator = std.testing.allocator;

    const source = "";

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 0);
}

test "parser handles Source in event field" {
    const allocator = std.testing.allocator;

    const source =
        \\~tor macro { code: Source } -> Source
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    const event = parse_result.source_file.items[0].event_decl;
    try std.testing.expect(event.input.fields[0].is_source);
    try std.testing.expectEqualStrings(event.input.fields[0].name, "code");
}

test "parser validates branch names" {
    const allocator = std.testing.allocator;

    // Valid branch name
    {
        const source =
            \\~tor test {}
            \\| valid-branch i32
            \\| another-one string
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        defer parser.deinit();

        var parse_result = try parser.parse();
        defer parse_result.deinit();

        try std.testing.expect(parse_result.source_file.items.len == 1);
        try std.testing.expect(parse_result.source_file.items[0] == .event_decl);
        const event = parse_result.source_file.items[0].event_decl;
        try std.testing.expect(event.branches.len == 2);
        // Names are kebab-canonical BYTES through the pipeline — no lowering at parse.
        try std.testing.expectEqualStrings(event.branches[0].name, "valid-branch");
        try std.testing.expectEqualStrings(event.branches[1].name, "another-one");
    }

    // Invalid branch name starting with number
    {
        const source =
            \\~tor test {}
            \\| 123invalid i32
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        parser.fail_fast = true;
        defer parser.deinit();

        const result = parser.parse();

        // Should fail due to invalid branch name
        try std.testing.expectError(error.ParseError, result);
        try std.testing.expect(parser.reporter.hasErrors());
    }
}

test "parser validates branch constructors" {
    const allocator = std.testing.allocator;

    // Valid branch constructor
    {
        const source =
            \\~tor test {}
            \\| ok string
            \\
            \\~test()
            \\| ok => ok { msg: "success" }
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        defer parser.deinit();

        var parse_result = try parser.parse();
        defer parse_result.deinit();

        try std.testing.expect(parse_result.source_file.items.len == 2);
    }

    // Invalid branch constructor with spaces in name
    {
        const source =
            \\~tor test {}
            \\| ok string
            \\
            \\~test()
            \\| ok => invalid name { msg: "fail" }
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        parser.fail_fast = true;
        defer parser.deinit();

        const result = parser.parse();

        // Should fail due to invalid branch name in constructor
        try std.testing.expectError(error.ParseError, result);
    }
}

test "parser handles shorthand notation in branch constructors" {
    const allocator = std.testing.allocator;

    const source =
        \\~tor test {}
        \\| ok { id: i32, value: i32 }
        \\
        \\~test => ok { r.user.id, 0 }
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 2);
    const ii = parse_result.source_file.items[1].immediate_impl;
    const bc = ii.value;
    try std.testing.expectEqualStrings(bc.branch_name, "ok");
    try std.testing.expect(bc.fields.len == 2);
    // In shorthand, r.user.id becomes field name "id" with value "r.user.id"
    try std.testing.expectEqualStrings(bc.fields[0].name, "id");
    try std.testing.expect(bc.fields[0].expression_str != null);
    try std.testing.expectEqualStrings(bc.fields[0].expression_str.?, "r.user.id");
    try std.testing.expectEqualStrings(bc.fields[1].name, "0");
    try std.testing.expect(bc.fields[1].expression_str != null);
    try std.testing.expectEqualStrings(bc.fields[1].expression_str.?, "0");
}

test "parser rejects old tap syntax" {
    const allocator = std.testing.allocator;

    // Old tap syntax should be rejected with helpful error message
    // Users should use ~tap(source -> dest) instead

    // Test: ~source -> dest (old output tap syntax)
    {
        const source =
            \\~file.read -> * | error e |> log.error(e)
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        parser.fail_fast = true;
        defer parser.deinit();

        // Should fail with ParseError
        const result = parser.parse();
        try std.testing.expectError(error.ParseError, result);
    }

    // Test: ~* -> dest (old wildcard source syntax)
    {
        const source =
            \\~* -> db.query | sql s |> log.sql(s)
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        parser.fail_fast = true;
        defer parser.deinit();

        const result = parser.parse();
        try std.testing.expectError(error.ParseError, result);
    }

    // Test: ~* -> * (old universal tap syntax)
    {
        const source =
            \\~* -> * |> transition t |> profiler.record(t)
        ;

        var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
        parser.fail_fast = true;
        defer parser.deinit();

        const result = parser.parse();
        try std.testing.expectError(error.ParseError, result);
    }
}

test "parser handles when clause with space" {
    const allocator = std.testing.allocator;

    const source =
        \\~poll()
        \\| key k when k.code == 'q' |> quit()
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 1);

    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .flow);

    const flow = item.flow;
    try std.testing.expect(flow.body.continuations.len == 1);

    const cont = flow.body.continuations[0];
    try std.testing.expectEqualStrings("key", cont.branch);
    try std.testing.expect(cont.binding != null);
    try std.testing.expectEqualStrings("k", cont.binding.?);

    // THIS IS THE KEY CHECK: condition should be populated
    try std.testing.expect(cont.condition != null);
    try std.testing.expectEqualStrings("k.code == 'q'", cont.condition.?);
}

test "parser handles when clause with parens for grouping" {
    const allocator = std.testing.allocator;

    const source =
        \\~poll()
        \\| key k when k.code == ('q') |> quit()
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    const flow = parse_result.source_file.items[0].flow;
    const cont = flow.body.continuations[0];

    try std.testing.expect(cont.condition != null);
    try std.testing.expectEqualStrings("k.code == ('q')", cont.condition.?);
}

test "parser handles sibling continuations with when guards" {
    const allocator = std.testing.allocator;

    // This is the pattern that caused "2 else cases ambiguous" error
    const source =
        \\~poll()
        \\| key k when k.code == 'q' |> quit()
        \\| key k |> handle_key(k)
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    const flow = parse_result.source_file.items[0].flow;

    // Should have 2 continuations
    try std.testing.expect(flow.body.continuations.len == 2);

    // First continuation: with when guard
    const cont1 = flow.body.continuations[0];
    try std.testing.expectEqualStrings("key", cont1.branch);
    try std.testing.expectEqualStrings("k", cont1.binding.?);
    try std.testing.expect(cont1.condition != null); // HAS when guard
    try std.testing.expectEqualStrings("k.code == 'q'", cont1.condition.?);

    // Second continuation: else case (no when guard)
    const cont2 = flow.body.continuations[1];
    try std.testing.expectEqualStrings("key", cont2.branch);
    try std.testing.expectEqualStrings("k", cont2.binding.?);
    try std.testing.expect(cont2.condition == null); // NO when guard - this is the else case
}

test "parser handles NESTED continuations with when guards" {
    const allocator = std.testing.allocator;

    // This is the pattern from hello.kz that becomes parse_error
    const source =
        \\~run()
        \\| ready t |> poll()
        \\    | key k when k.code == 'q' |> cleanup()
        \\        | done |> _
        \\    | key k |> handle_key(k)
        \\        | done |> _
        \\| err _ |> _
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    // This test CURRENTLY FAILS - the flow is being parsed as a parse_error
    // When fixed, this should become a flow with nested continuations
    try std.testing.expect(parse_result.source_file.items.len == 1);
    try std.testing.expect(parse_result.source_file.items[0] == .flow);

    const flow = parse_result.source_file.items[0].flow;

    // Top level has 2 continuations: ready and err
    try std.testing.expect(flow.body.continuations.len == 2);

    // First top-level continuation: ready t |> poll()
    const ready_cont = flow.body.continuations[0];
    try std.testing.expectEqualStrings("ready", ready_cont.branch);
    try std.testing.expectEqualStrings("t", ready_cont.binding.?);

    // ready should have nested continuations (key with when, key without when)
    // The node should be poll(), and poll's continuations should have when guards
}

test "parser rejects single empty branch as redundant" {
    const allocator = std.testing.allocator;

    const source =
        \\~tor done {}
        \\| done
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    parser.fail_fast = true;
    defer parser.deinit();

    const result = parser.parse();
    try std.testing.expectError(error.ParseError, result);

    // Verify the specific error message
    try std.testing.expect(parser.reporter.hasErrors());
    const first_error = parser.reporter.errors.items[0];
    try std.testing.expectEqual(errors.ErrorCode.PARSE003, first_error.code);
    try std.testing.expect(std.mem.indexOf(u8, first_error.message, "single branch 'done'") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_error.message, "void tor") != null);
}

test "parser allows void event with zero branches" {
    const allocator = std.testing.allocator;

    const source =
        \\~tor done {}
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(!parser.reporter.hasErrors());
    try std.testing.expect(parse_result.source_file.items.len == 1);
    try std.testing.expect(parse_result.source_file.items[0] == .event_decl);
    const event = parse_result.source_file.items[0].event_decl;
    try std.testing.expect(event.branches.len == 0);
}

test "parser rejects single identity branch — collapse to bare return" {
    const allocator = std.testing.allocator;

    // An identity branch carrying a single type payload (`| ok i32`) is a
    // one-variant tag union — no different from a compound single branch
    // (`| ok { .. }`). Both collapse to the bare-return form `-> i32`; the
    // parser enforces it identically (Lars-ruled 2026-07-15: identity single
    // payloads are handled the same as any other single continuation branch).
    const source =
        \\~tor result {}
        \\| ok i32
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    parser.fail_fast = true;
    defer parser.deinit();

    const result = parser.parse();
    try std.testing.expectError(error.ParseError, result);

    try std.testing.expect(parser.reporter.hasErrors());
    const first_error = parser.reporter.errors.items[0];
    try std.testing.expectEqual(errors.ErrorCode.PARSE003, first_error.code);
    try std.testing.expect(std.mem.indexOf(u8, first_error.message, "one-variant tag union") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_error.message, "bare return") != null);
}

test "parser allows two empty branches" {
    const allocator = std.testing.allocator;

    const source =
        \\~tor result {}
        \\| ok
        \\| err
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(!parser.reporter.hasErrors());
    try std.testing.expect(parse_result.source_file.items.len == 1);
    try std.testing.expect(parse_result.source_file.items[0] == .event_decl);
    const event = parse_result.source_file.items[0].event_decl;
    try std.testing.expect(event.branches.len == 2);
}

test "item gate classifies explicit provider heads only" {
    // Only a flag()/cflag()/env()/command() head gates an item. Bare
    // atoms, comparisons, negations, and other calls stay inert markers —
    // annotations are opaque strings (310_010) and items (unlike imports)
    // carry a phase vocabulary that must never evaluate.
    try std.testing.expect(Parser.isGateEntry("flag(my-flag)"));
    try std.testing.expect(Parser.isGateEntry("cflag(x)"));
    try std.testing.expect(Parser.isGateEntry("env(HOME)"));
    try std.testing.expect(Parser.isGateEntry("command(explain)"));
    try std.testing.expect(Parser.isGateEntry("not flag(x)"));
    try std.testing.expect(Parser.isGateEntry("flag(a) && flag(b)"));
    try std.testing.expect(!Parser.isGateEntry("comptime"));
    try std.testing.expect(!Parser.isGateEntry("default"));
    try std.testing.expect(!Parser.isGateEntry("depends_on(a, b)"));
    try std.testing.expect(!Parser.isGateEntry("!"));
    try std.testing.expect(!Parser.isGateEntry("!debug"));
    try std.testing.expect(!Parser.isGateEntry("my-flag"));
    try std.testing.expect(!Parser.isGateEntry("build == \"release\""));
    try std.testing.expect(!Parser.isGateEntry("version>=2.0"));
    try std.testing.expect(!Parser.isGateEntry("a && b"));
    try std.testing.expect(!Parser.isGateEntry("myflag(x)"));
    try std.testing.expect(!Parser.isGateEntry("x.flag(y)"));
    try std.testing.expect(!Parser.isGateEntry("doc(\"use flag(x)\")"));
}
test "item gate filters event decls at parse time" {
    const allocator = std.testing.allocator;
    const source =
        \\~[flag(missing)]tor gated {}
        \\~tor kept {}
    ;
    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();
    var parse_result = try parser.parse();
    defer parse_result.deinit();
    try std.testing.expect(!parser.reporter.hasErrors());
    try std.testing.expect(parse_result.source_file.items.len == 1);
    try std.testing.expect(parse_result.source_file.items[0] == .event_decl);
}

test "parser lands [parallel] on a for-invocation's annotations" {
    const allocator = std.testing.allocator;

    // Pin: `! as a |> [parallel]for(1..4)` — the bracketed annotation prefix on
    // the invocation lands in invocation.annotations (["parallel"]), the same
    // slot [size(16k)] rides on std/fmt:ln calls. This is the @threaded-scope
    // surface marker the threaded checker seeds from (frag: locksets).
    const source =
        \\~capture { acc: 0[i64] }
        \\! as a |> [parallel]for(1..4)
        \\    ! each i |> captured { acc: i }
    ;

    var parser = try Parser.init(allocator, source, "test.kz", &[_][]const u8{}, null);
    defer parser.deinit();

    var parse_result = try parser.parse();
    defer parse_result.deinit();

    try std.testing.expect(parse_result.source_file.items.len == 1);
    const item = parse_result.source_file.items[0];
    try std.testing.expect(item == .flow);

    const flow = item.flow;
    try std.testing.expect(flow.body.continuations.len >= 1);

    // Find the `for` continuation and assert the annotation landed.
    var found = false;
    for (flow.body.continuations) |*cont| {
        if (cont.node) |*step| {
            const inv = switch (step.*) {
                .invocation => step.invocation,
                .label_with_invocation => step.label_with_invocation.invocation,
                else => continue,
            };
            if (inv.path.segments.len == 1 and std.mem.eql(u8, inv.path.segments[0], "for")) {
                try std.testing.expectEqual(@as(usize, 1), inv.annotations.len);
                try std.testing.expectEqualStrings("parallel", inv.annotations[0]);
                found = true;
            }
        }
    }
    try std.testing.expect(found);
}

test "kmd: markdown lines are host_lines, ~ at col 0 is Koru" {
    const allocator = std.testing.allocator;
    const source =
        \\# Title
        \\
        \\Prose with `code` and | a | b | table-ish text.
        \\
        \\~import std/io
        \\
        \\More prose.
    ;
    var parser = try Parser.init(allocator, source, "page.kmd", &[_][]const u8{}, null);
    defer parser.deinit();
    var result = try parser.parse();
    defer result.deinit();

    var host_lines: usize = 0;
    var imports: usize = 0;
    for (result.source_file.items) |item| {
        switch (item) {
            .host_line => |hl| {
                host_lines += 1;
                // Document text is verbatim — pipes and hashes intact.
                if (host_lines == 1) try std.testing.expectEqualStrings("# Title", hl.content);
            },
            .import_decl => imports += 1,
            else => {},
        }
    }
    try std.testing.expectEqual(@as(usize, 6), host_lines); // 6 doc lines incl. blanks
    try std.testing.expectEqual(@as(usize, 1), imports); // ~import became a construct

    // Implicit comptime stamp (docs/KMD.md).
    var saw_comptime = false;
    for (result.source_file.module_annotations) |a| {
        if (std.mem.eql(u8, a, "comptime")) saw_comptime = true;
    }
    try std.testing.expect(saw_comptime);
}

test "kmd: fenced code blocks are opaque — ~ lines inside stay text" {
    const allocator = std.testing.allocator;
    const source =
        \\Before.
        \\
        \\```koru
        \\~not real koru()
        \\~~~
        \\``` 
        \\still inside? no - closed by ```
        \\
    ;
    var parser = try Parser.init(allocator, source, "doc.kmd", &[_][]const u8{}, null);
    defer parser.deinit();
    var result = try parser.parse();
    defer result.deinit();

    var fence_saw_tilde = false;
    for (result.source_file.items) |item| {
        switch (item) {
            .host_line => |hl| {
                if (std.mem.eql(u8, hl.content, "~not real koru()")) fence_saw_tilde = true;
            },
            .flow => return error.UnexpectedFlow, // nothing here is a construct
            else => {},
        }
    }
    try std.testing.expect(fence_saw_tilde);
}

test "kmd: ~~ and indented ~ are document text, not sigils" {
    const allocator = std.testing.allocator;
    const source =
        \\~~strikethrough~~
        \\
        \\    ~indented code line
    ;
    var parser = try Parser.init(allocator, source, "doc.kmd", &[_][]const u8{}, null);
    defer parser.deinit();
    var result = try parser.parse();
    defer result.deinit();

    var n: usize = 0;
    for (result.source_file.items) |item| {
        switch (item) {
            .host_line => n += 1,
            else => return error.ExpectedOnlyHostLines,
        }
    }
    try std.testing.expectEqual(@as(usize, 3), n);
}

test "multiline subflow source fits a bounded parse arena and preserves blank lines" {
    // Retaining a new copy of each growing prefix costs over 4 MiB for this 17 KiB block.
    const row = "0123456789abcdef0123456789abcdef";
    const source = "~run = std/io:print.blk {\n" ++ ("    " ++ row ++ "\n") ** 512 ++ "\n    last\n}";
    const expected = (row ++ "\n") ** 512 ++ "\nlast";
    const storage = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(storage);
    var fixed = std.heap.FixedBufferAllocator.init(storage);
    var parser = try Parser.init(fixed.allocator(), source, "test.kz", &.{}, null);
    defer parser.deinit();
    var result = try parser.parse();
    defer result.deinit();

    try std.testing.expectEqual(1, result.source_file.items.len);
    const item = result.source_file.items[0];
    try std.testing.expect(item == .flow);
    const invocation = item.flow.body.node.?.invocation;
    try std.testing.expectEqualStrings(expected, invocation.args[0].value);
}
