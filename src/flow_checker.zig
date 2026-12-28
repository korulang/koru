const std = @import("std");
const log = @import("log");
const ast = @import("ast");
const errors = @import("errors");
const branch_checker = @import("branch_checker");
const annotation_parser = @import("annotation_parser");
const expression_parser = @import("expression_parser");
const phantom_parser = @import("phantom_parser");
const struct_literal = @import("struct_literal");

/// The flow checker validates control flow properties:
/// 1. When-clause exhaustiveness (exactly one continuation without `when` per branch)
/// 2. When-clause determinism (no ambiguous else cases)
/// 3. Branch coverage (all required branches must be handled)
/// 4. Optional branches (can be skipped, |* residual is optional)
///
/// Check modes:
/// - frontend: Syntactic checks (KORU100 unused binding, KORU104 expression purity) - runs before transforms
///             Note: KORU100 skips [transform] invocations since binding usage isn't visible until after transform
/// - all: Full validation (KORU050/051 when-clause, KORU100 for transforms, KORU021/022 branch coverage) - runs after transforms
///
/// Duplicate-named branches are a COMPTIME EXPRESSION TOOL (ruled 2026-07-17):
/// a transform consumes same-named branches as data (std/parser grammars:
/// ordered-choice alternatives sharing a head). The tree must normalize before
/// emission, so ambiguity (KORU050/051) is only judgeable AFTER transforms —
/// frontend never rejects it.
pub const CheckMode = enum {
    /// Frontend mode: Syntactic checks that can run before transforms
    /// Checks: KORU100 (unused binding, skips [transform] invocations), KORU104
    frontend,

    /// Full mode: All checks including branch coverage
    /// Must run after transforms are applied (backend)
    /// Checks: KORU050/051 (when-clause exhaustiveness), KORU100 (for transforms), KORU021 (unknown branch), KORU022 (missing branch)
    all,
};

pub const FlowChecker = struct {
    allocator: std.mem.Allocator,
    reporter: *errors.ErrorReporter,
    ast_items: ?[]const ast.Item, // Full AST for event lookups
    mode: CheckMode,

    /// `~[prototype]` module opt-in — see ShapeChecker.prototype_mode. Set by
    /// the check-flow pass from module_annotations; relaxes terminal-branch
    /// coverage the same way (unhandled `|` => synthesized @panic hole). Note:
    /// flow-check runs AFTER auto-discharge synthesis, so the hole arm usually
    /// already exists by here; this keeps the two checkers consistent.
    prototype_mode: bool = false,

    /// Names KORU108 already refused as bound-somewhere-but-off-path this
    /// flow. A binding with an off-path reference is not "unused" — the
    /// scope error is the one diagnostic that says so; suppressing the
    /// derivative KORU100 keeps one root cause to one message (320_194).
    /// Cleared per validateFlow; only populated in .frontend (KORU108's mode).
    off_path_refs: std.StringHashMap(void) = undefined,

    pub fn init(allocator: std.mem.Allocator, reporter: *errors.ErrorReporter) !FlowChecker {
        return initWithMode(allocator, reporter, .all);
    }

    pub fn initWithMode(allocator: std.mem.Allocator, reporter: *errors.ErrorReporter, mode: CheckMode) !FlowChecker {
        var off_path_refs = std.StringHashMap(void).init(allocator);
        errdefer off_path_refs.deinit();
        return FlowChecker{
            .allocator = allocator,
            .reporter = reporter,
            .ast_items = null,
            .mode = mode,
            .off_path_refs = off_path_refs,
        };
    }

    pub fn deinit(self: *FlowChecker) void {
        self.off_path_refs.deinit();
    }

    /// Check an entire source file for control flow validity
    pub fn checkSourceFile(self: *FlowChecker, source_file: *const ast.Program) !void {
        // Store AST for event lookups
        self.ast_items = source_file.items;

        // ~[prototype] relaxes terminal exhaustiveness/unknowns wherever the
        // checker runs — the check-flow pass also sets this explicitly for
        // `.all`; reading it here covers the `.frontend` run too.
        for (source_file.module_annotations) |ann| {
            if (std.mem.eql(u8, ann, "prototype")) self.prototype_mode = true;
        }

        // Walk all flows and validate control flow
        for (source_file.items) |*item| {
            switch (item.*) {
                .flow => |*flow| {
                    try self.validateFlow(flow, flow.location);
                },
                .proc_decl => {},
                // A field default is an expression carrier that lives on the
                // declaration rather than inside a flow — the emitter splices
                // it verbatim into the Input struct. It must pass the same
                // KORU104 expression-admission wall.
                .event_decl => |*ev| {
                    if (self.mode == .frontend) {
                        try self.checkFieldDefaultsPurity(ev);
                        try self.checkTorParamTypes(ev);
                    }
                },
                // `~event -> expr` bare-return impls are their own item kind;
                // the produce expression rides in value.plain_value and must
                // pass the KORU104 expression-admission wall too.
                .immediate_impl => |*ii| {
                    if (self.mode == .frontend) {
                        try self.checkBranchConstructorPurity(&ii.value, ii.location);
                        try self.checkImplMatchesDecl(ii);
                    }
                },
                .module_decl => |*module| {
                    // KORU141 wall: a comptime-mode module cannot declare taps.
                    // The comptime pipeline does not expand transforms (no
                    // unbounded recompiles by design), so an unexpanded tap-flow
                    // would leak into generated backend code as a bare invocation
                    // carrying raw pattern syntax. Walled here — the earliest
                    // point that sees both the module mode and the tap shape.
                    const comptime_module = annotation_parser.hasPart(module.annotations, "comptime");
                    // Validate flows in imported modules
                    for (module.items) |*module_item| {
                        switch (module_item.*) {
                            .flow => |*flow| {
                                if (self.mode == .frontend and comptime_module and flowIsTapDecl(flow)) {
                                    try self.reporter.addErrorAtLocationWithHint(
                                        .KORU141,
                                        flow.location,
                                        "taps are not supported in a ~[comptime] module — the comptime pipeline does not expand transforms (module '{s}')",
                                        .{module.logical_name},
                                        "drop the tap, or remove the module's comptime mode so the tap runs at runtime (see std/profiler)",
                                        .{},
                                    );
                                    continue;
                                }
                                try self.validateFlow(flow, flow.location);
                            },
                            .proc_decl => {},
                            .event_decl => |*ev| {
                                if (self.mode == .frontend) {
                                    try self.checkFieldDefaultsPurity(ev);
                                    try self.checkTorParamTypes(ev);
                                }
                            },
                            .immediate_impl => |*ii| {
                                if (self.mode == .frontend) {
                                    try self.checkBranchConstructorPurity(&ii.value, ii.location);
                                    try self.checkImplMatchesDecl(ii);
                                }
                            },
                            else => {},
                        }
                    }
                },
                else => {},
            }
        }

        // Check if any errors were reported
        if (self.reporter.hasErrors()) {
            return error.FlowValidationFailed;
        }
    }

    fn validateFlow(self: *FlowChecker, flow: *const ast.Flow, location: errors.SourceLocation) !void {
        const is_transformed = flow.inline_body != null or flow.preamble_code != null;
        self.off_path_refs.clearRetainingCapacity();

        // Check if this flow is a transform invocation (like ~tap)
        // Transform flows allow multi-branch fan-out (multiple handlers for same branch)
        const is_transform_flow = self.isTransformFlow(flow);

        // === FRONTEND CHECKS (syntactic, always run) ===
        // These run even for transformed flows

        // KORU211: a `#label` anchor declares a fold's re-dispatch target —
        // it wraps the anchored call's RUNTIME invocation. At flow-head
        // position the parser lifts `#L` onto flow.pre_label, OFF the
        // invocation the transform receives — so a keyword/comptime/transform
        // head call is consumed at compile time with no way to carry the
        // label into its rewrite. The anchor emits no `label:` block and
        // every `@label` jump dangles into Zig as `continue :label` against
        // a missing label (the jump's args are declared with the transform's
        // AST-level parameter types — `Expression` does not exist at
        // runtime). A label may only anchor a runtime tor invocation.
        // Frontend only: the anchor and the invoked decl are both visible on
        // the unexpanded AST — post-transform the site is consumed entirely.
        // Mid-chain `|> #L inv` is NOT covered: there label+invocation travel
        // together inside the transform's site, and a transform that honors
        // the anchor re-emits it on its generated runtime call (ring.dequeue,
        // supervised's labeled retry fold — pinned working shapes).
        if (self.mode == .frontend) {
            if (try self.checkLabelAnchorsRuntime(flow, location)) return;
        }

        // KORU104: the expression-admission wall — calls are not expressions,
        // anywhere. Frontend mode only: it runs pre-transform, so every
        // expression text in the AST is user-authored surface syntax (post-
        // transform nodes carry synthesized code the wall must not judge).
        if (self.mode == .frontend and !is_transformed) {
            try self.checkExpressionPurity(&flow.body);
        }

        // KORU106: the no-shadowing wall. Frontend mode only — the shape is
        // visible on the unexpanded AST, and a transform's lowered output
        // carries synthesized names this rule has no business judging.
        if (self.mode == .frontend and !is_transformed and !is_transform_flow) {
            var scope: std.ArrayList(ScopedBind) = .empty;
            defer scope.deinit(self.allocator);
            try self.checkShadowing(&flow.body, &scope);
        }

        // KORU107: the [mutable] gate on `&name` borrows. A binding emits
        // `const` unless its bind site is annotated [mutable] (then `var`),
        // so `&name` produces `*const` — a pointer that only ever reaches
        // `*const` slots. Feeding it to a `*T` parameter sailed through every
        // pass and died in Zig codegen on emitted coordinates (unannotated
        // `ptr: &r` in 020_007's shape). Frontend only, and transform flows
        // excluded: the rule judges user-authored bindings against
        // user-authored arg text, and transform arguments carry `&` as DATA
        // (regex/grammar text), not borrows.
        if (self.mode == .frontend and !is_transformed and !is_transform_flow) {
            var borrow_scope: std.ArrayList(BorrowScopeBind) = .empty;
            defer borrow_scope.deinit(self.allocator);
            try self.checkMutableBorrows(&flow.body, &borrow_scope);
        }

        // KORU108: a reference to a name the flow binds SOMEWHERE, on a path
        // that does not bind it — an arm binding read at the join after the
        // arms, or a sibling arm's binding read from a disjoint branch. Core
        // call arguments only: `source`/expression args (`stored {…}` bodies,
        // `{{ }}` interpolation, transform expression params) are library
        // syntax this pass must not open, and a [transform] invocation's own
        // args are likewise data (the transform consumes the text, the call's
        // continuations are still real steps — the exemption is PER-
        // INVOCATION, not per-flow, or a print.ln-headed chain would carry
        // its armed steps past the check: 400_213). Bound set and path scope
        // come from ONE enumeration of name-introducing sites — a kind the
        // enumeration misses can neither enter the set nor flag.
        if (self.mode == .frontend and !is_transformed) {
            var bound = std.StringHashMap(BindSite).init(self.allocator);
            defer bound.deinit();
            try self.collectFlowBinds(&flow.body, &bound);
            var ref_scope: std.ArrayList([]const u8) = .empty;
            defer ref_scope.deinit(self.allocator);
            // Impl flows see their event's input fields everywhere — `n` in
            // `load = if(n < 0) | then …` is a param, never an arm's binding.
            var member_ctx = MemberCtx{};
            if (flow.impl_of) |*iop| {
                if (self.findEventDecl(iop)) |decl| {
                    member_ctx.decl = decl;
                    for (decl.input.fields) |f| {
                        if (f.name.len > 0 and f.name[0] != '_') try ref_scope.append(self.allocator, f.name);
                    }
                }
            }
            // Kernel DSL: inside `std/kernel:init(T)` / `pairwise(T)` flows,
            // `| computed` and `| kernel` branch bindings carry T receivers —
            // `c[i].x-c` in their bodies needs T's field set to teach.
            if (flow.body.node) |*head_node| {
                if (head_node.* == .invocation) {
                    const head = &head_node.invocation;
                    if (head.path.module_qualifier) |mq| {
                        if (std.mem.eql(u8, mq, "std.kernel") and head.path.segments.len == 1 and
                            (std.mem.eql(u8, head.path.segments[0], "init") or std.mem.eql(u8, head.path.segments[0], "pairwise")))
                        {
                            if (head.args.len > 0) {
                                member_ctx.kernel_shape = std.mem.trim(u8, head.args[0].value, "\" ");
                            }
                        }
                    }
                }
            }
            try self.checkUnboundReferences(&flow.body, &ref_scope, &bound, &member_ctx);
        }

        // KORU207 used to live here: a `!` arm on an impl flow's head
        // lowered into a context-free `Handlers_*` fn that could not see
        // the enclosing handler's locals, so a param reference had to be
        // refused. Effect-arm Handlers structs now carry a captures record
        // (emitter synthesizes a module-level generic `__HandlersCaps_*`
        // factory whose container vars receive the outer bindings at the
        // call site), so the names DO cross and the refusal was deleted —
        // 400_208 flips to a SUCCESS pin for the same program shape.

        // KORU021 (source half): an unknown arm name is a misspelling wherever
        // it is spelled — but the `.all` pass only sees what transforms left
        // standing. A consuming transform (capture dissolving `| captured`
        // into a grafted void-chain) carries user-written arms into
        // is_transformed_subtree, where every coverage walk stops — a
        // `| missing` inside rides through unrefused (510_125). Pre-transform
        // every arm is user-authored surface syntax, so the unknown-name half
        // of coverage runs here. Missing-branch coverage stays `.all`-only:
        // transforms and auto-discharge legitimately synthesize the arms that
        // satisfy it.
        if (self.mode == .frontend and !is_transformed) {
            try self.validateCoverageAt(&flow.inv().path, flow.body.continuations, location, false);
            for (flow.body.continuations) |*cont| {
                try self.validateChainCoverage(cont, false);
            }
        }

        // Check for duplicate branch handlers at each level. On a hit the tree
        // is structurally ambiguous — skip the rest of this flow's judgments
        // (when-clause ambiguity, coverage) so one defect yields ONE diagnostic;
        // other flows still validate, and checkSourceFile fails via the
        // standard hasErrors → FlowValidationFailed path.
        if (!is_transform_flow) {
            if (try self.checkDuplicateBranchHandlers(flow.body.continuations, location)) {
                return;
            }
        }

        // KORU037 / KORU054 (RULING 1): ban a no-op `_` body on an OPTIONAL
        // branch — `! ?` effect and `| ?` terminal alike. Frontend only: the
        // rule judges consumer spelling, and the frontend AST is the only tree
        // where every arm is user-authored — `.all` mode sees the discharge
        // inserter's minted optional-arm padding, which is structurally
        // identical to the banned spelling. Transform flows take the check too,
        // resolved against the invoked decl's MODULE vocabulary: transforms
        // forward arms to sibling decls (`vaxis:run` transplants `!` arms onto
        // a generated `step` call), so `tick`'s optionality lives on `step`,
        // not `run`. A transform's DATA arms (regex patterns, parser
        // alternatives) match no declared branch and never fire.
        if (self.mode == .frontend) {
            const head_decl = self.findEventDecl(&flow.inv().path);
            const arm_branches: []const ast.Branch = if (is_transform_flow)
                try self.moduleArmVocabulary(head_decl)
            else if (head_decl) |d| d.branches else &.{};
            if (try self.checkOptionalNoopDiscard(flow.body.continuations, arm_branches)) return;
            // KORU039 (RULING 3): a no-op `_` effect handler whose branch is
            // already handled by a sibling. Stays exempt on transform
            // invocations — fan-out transforms legitimately repeat arm names.
            if (!is_transform_flow) {
                if (try self.checkEffectDiscardSibling(flow.body.continuations)) return;
            }
        }

        // The declared branches of the event this flow invokes — threaded into
        // the when-clause checker so RULING 2 can tell an OPTIONAL effect branch
        // (no else required) from a required/terminal one (else required).
        const flow_decl = self.findEventDecl(&flow.inv().path);
        const flow_branches: []const ast.Branch = if (flow_decl) |d| d.branches else &.{};

        // When-clause checks judge AMBIGUITY, and ambiguity only exists after
        // transforms have consumed their same-named branches (comptime data —
        // e.g. std/parser ordered-choice alternatives). Post-transform only.
        // Skip for transformed flows (structure has changed) and for transform
        // invocations (like ~tap) which use fan-out semantics.
        if (self.mode == .all and !is_transformed and !is_transform_flow) {
            // Validate when-clause exhaustiveness for all continuations (KORU050, KORU051)
            try self.validateWhenClauseExhaustiveness(flow.body.continuations, location, flow_branches);
        }

        // The flow HEAD's bind-position destructure (`~f(): { name, age } |> ...`)
        // is on flow.body itself, not one of its continuations, so the loop below
        // never sees it. Check its field usage here (usage lives in the head's
        // downstream continuations, which validateDestructureUsage searches).
        if (flow.body.node) |hn| {
            if (hn == .invocation and hn.invocation.return_destructure.len > 0) {
                const skip_check = self.mode == .frontend and self.isDeferredBindingInvocation(&flow.body);
                if (!skip_check) {
                    try self.refuseIgnoredDestructureAnnotations(&flow.body, hn.invocation.return_destructure);
                    try self.validateReturnDestructureUsage(&flow.body, hn.invocation.return_destructure);
                }
            }
        }

        // The head's plain chain bind (`~f(): x |> ...`) is on flow.body for the
        // same reason its destructure is, and the continuation loop below never
        // reaches it either.
        try self.validateReturnBindingUsage(&flow.body, self.flowRootIsTransform(flow) or self.isDeferredBindingInvocation(&flow.body));

        // Recursively validate nested continuations and bindings
        // KORU100 runs even for transformed flows - checks inside ForeachNode etc.
        // A flow whose ROOT invocation is a [transform] event consumes its arm
        // bindings as transform DATA (std/parser's `! rule <name>` arms: the
        // binding IS the rule name) — usage is invisible until the transform
        // runs, so frontend defers them, same doctrine as the per-continuation
        // isDeferredBindingInvocation.
        const root_is_transform = self.flowRootIsTransform(flow);
        // The flow head is what these top-level branches hang off; its event
        // decl is where an arm's payload obligation is written.
        const head_path: ?*const ast.DottedPath = if (flow.body.node) |*hn|
            (if (hn.* == .invocation) &hn.invocation.path else null)
        else
            null;
        for (flow.body.continuations) |*cont| {
            // Nested when-clause ambiguity: post-transform only, same ruling
            // as the top-level check above.
            if (self.mode == .all and !is_transformed) {
                try self.validateContinuationWhenClauses(
                    cont,
                    if (cont.location.line != 0) cont.location else location,
                );
            }
            if (!is_transformed) {
                try self.validateBranchesHangOffPickers(cont);
            }
            // KORU100: Unused binding check
            // In frontend mode, skip for [transform] invocations (binding usage not visible until after transform)
            // In backend mode (all), check everything (transforms have run)
            try self.validateBindingUsage(cont, root_is_transform, head_path);
        }

        // === BACKEND CHECKS (semantic, require event lookups and transforms) ===

        // KORU110: bare ~proc declarations (no |variant) are unresolvable.
        // Walk all invocations in this flow and flag any whose event resolves
        // only to bare procs. Runs in both modes — it's a structural rule.
        if (!is_transformed) {
            try self.validateInvocationResolution(flow);
        }

        if (self.mode == .all and !is_transformed) {
            // Validate branch coverage (KORU021, KORU022) at the flow head AND
            // at every mid-chain call site. Only runs in 'all' mode - requires
            // transforms to be applied first. Skipped for transformed flows -
            // their branch structure has changed.
            try self.validateBranchCoverage(flow, location);
            for (flow.body.continuations) |*cont| {
                try self.validateChainCoverage(cont, true);
            }
            try self.validateFoldExits(flow);

            // Report every offending call site, then fail once.
            if (self.reporter.hasErrors()) {
                return error.FlowValidationFailed;
            }
        }
    }

    // =========================================================================
    // KORU104 — the expression-admission wall.
    //
    // An expression admits atoms, operators, and builtins — never a call.
    // Composition lives in the flow via explicit binds (`tor(args): x |>`),
    // which is what keeps purity, obligation accounting, and lifetime proofs
    // sound: every analysis treats expressions as opaque effect-free
    // computation, so a call hiding inside one is invisible to all of them.
    //
    // This walk is the SINGLE choke point for every expression-carrying
    // position reachable from a flow: invocation arguments (which covers
    // `if(...)` conditions and `for(...)` bounds — both parse as invocation
    // args), `when` clauses, produce (`->`) bodies, branch-constructor and
    // captured fields, label-jump args, and body-position expressions. The
    // per-surface guards that predate it (PARSE003 branch ctors, std/io
    // interpolations) stay as parse-time belts; this is the wall.
    // =========================================================================

    fn reportCallInExpression(self: *FlowChecker, surface: []const u8, location: errors.SourceLocation) !void {
        try self.reporter.addErrorWithHint(
            .KORU104,
            location.line,
            location.column,
            "nested call in {s} — calls are not expressions; use tor chaining: bind the result first",
            .{surface},
            "rewrite as `tor(args): x |> ...` and use `x` here",
            .{},
        );
    }

    fn exprTextHasCall(self: *FlowChecker, text: []const u8) bool {
        if (text.len == 0) return false;
        return expression_parser.textContainsCall(self.allocator, text);
    }

    fn checkExpressionPurity(self: *FlowChecker, cont: *const ast.Continuation) anyerror!void {
        // Transform-grafted subtrees carry synthesized code, not user syntax.
        if (cont.is_transformed_subtree) return;

        if (cont.condition) |c| {
            if (self.exprTextHasCall(c)) {
                try self.reportCallInExpression("the `when` condition", cont.location);
            }
        }
        if (cont.node) |*node| {
            try self.checkNodeExpressionPurity(node, cont.location);
        }
        for (cont.continuations) |*nested| {
            try self.checkExpressionPurity(nested);
        }
    }

    fn checkNodeExpressionPurity(self: *FlowChecker, node: *const ast.Node, location: errors.SourceLocation) anyerror!void {
        switch (node.*) {
            .invocation => |*inv| try self.checkInvocationArgsPurity(inv, location),
            .label_with_invocation => |*lwi| try self.checkInvocationArgsPurity(&lwi.invocation, location),
            .label_jump => |*lj| {
                // A label jump targets a `#label` anchor, not a proc directly —
                // there is no invocation path here to resolve against a
                // `|template|` proc, so the exemption stays as before.
                for (lj.args) |*arg| try self.checkArgPurity(arg, location, true);
            },
            .branch_constructor => |*bc| try self.checkBranchConstructorPurity(bc, location),
            .conditional => |*c| {
                if (self.exprTextHasCall(c.condition)) {
                    try self.reportCallInExpression("the condition", location);
                }
                for (c.branches) |*branch| {
                    for (branch.body) |*bcont| try self.checkExpressionPurity(bcont);
                }
            },
            .conditional_block => |*cb| {
                if (cb.condition) |cnd| {
                    if (self.exprTextHasCall(cnd)) {
                        try self.reportCallInExpression("the condition", location);
                    }
                }
                for (cb.nodes) |*n| try self.checkNodeExpressionPurity(n, location);
            },
            .foreach => |*fe| {
                if (self.exprTextHasCall(fe.iterable)) {
                    try self.reportCallInExpression("an iteration bound", location);
                }
                for (fe.branches) |*branch| {
                    for (branch.body) |*bcont| try self.checkExpressionPurity(bcont);
                }
            },
            .expression => |text| {
                if (self.exprTextHasCall(text)) {
                    try self.reportCallInExpression("an expression body", location);
                }
            },
            // switch_result / assignment / inline_code are transform-generated
            // (never present pre-transform); terminal / labels carry no
            // expression text.
            else => {},
        }
    }

    /// KORU021: the impl FORM must be the form the declaration declared, and a
    /// branch it constructs must be one the declaration declares.
    ///
    /// `-> expr` (bare return) pairs with `EventDecl.return_type`;
    /// `=> <branch> <value>` pairs with `EventDecl.branches`. Get it wrong and
    /// the frontend used to accept both halves and hand the disagreement to
    /// Zig, which reports it against `output_emitted.zig` — a file the author
    /// never opened — in Zig's vocabulary about a union Zig synthesised
    /// (510_112 / 510_113 / 510_114 carry the three raw messages verbatim).
    ///
    /// Every fact needed is present at parse time and in ONE file: the AST
    /// holds `is_bare_return` and `branch_name` on the impl, and `branches` /
    /// `return_type` on the decl. No flow analysis, no inference, no
    /// cross-module reach — so when `findEventDecl` cannot see the decl
    /// (one-file visibility) this says nothing at all rather than guessing.
    fn checkImplMatchesDecl(self: *FlowChecker, ii: *const ast.ImmediateImpl) anyerror!void {
        const decl = self.findEventDecl(&ii.event_path) orelse return;
        // A `~[prototype]` module opts out of branch-shape strictness the same
        // way it opts out of terminal coverage.
        if (self.prototype_mode) return;

        // Impl produce text gets the same name-resolution scan flow bodies
        // do — immediate impls never entered checkUnboundReferences, so the
        // kebab traps (KORU181 name position, KORU182 member position) sat
        // unguarded in `tor -> a-b` / `-> p.x-c` until the host's own error.
        var impl_scope: std.ArrayList([]const u8) = .empty;
        defer impl_scope.deinit(self.allocator);
        for (decl.input.fields) |f| {
            if (f.name.len > 0 and f.name[0] != '_') try impl_scope.append(self.allocator, f.name);
        }
        var impl_bound = std.StringHashMap(BindSite).init(self.allocator);
        defer impl_bound.deinit();
        const member_ctx = MemberCtx{ .decl = decl };
        if (ii.value.plain_value) |pv|
            try self.checkNameTokenScan(pv, ii.location, impl_scope.items, &impl_bound, &member_ctx);
        for (ii.value.fields) |field| {
            if (field.expression_str) |expr|
                try self.checkNameTokenScan(expr, ii.location, impl_scope.items, &impl_bound, &member_ctx);
        }

        const name = if (ii.event_path.segments.len > 0)
            ii.event_path.segments[ii.event_path.segments.len - 1]
        else
            "?";

        var names_buf: [512]u8 = undefined;

        if (ii.value.is_bare_return) {
            if (decl.branches.len > 0) {
                try self.reporter.addErrorAtLocationWithHint(
                    .KORU021,
                    ii.location,
                    "tor '{s}' declares branches, so its implementation constructs one — a bare return (`->`) produces no branch tag",
                    .{name},
                    "implement it with the branch constructor instead: `~{s} => <branch> <value>`, naming one of: {s}",
                    .{ name, branchNameList(&names_buf, decl) },
                );
            }
            try self.checkBareReturnOwnsPayload(ii, decl, name);
            return;
        }

        // Branch-constructor form (`=> <branch> <value>`).
        if (ii.value.branch_name.len == 0) return;
        if (decl.branches.len == 0) {
            try self.reporter.addErrorAtLocationWithHint(
                .KORU021,
                ii.location,
                "tor '{s}' declares no branches, so it has no branch '{s}' to construct",
                .{ name, ii.value.branch_name },
                "it produces a bare return, so implement it that way: `~{s} -> <value>`",
                .{name},
            );
            return;
        }
        for (decl.branches) |*b| {
            if (std.mem.eql(u8, b.name, ii.value.branch_name)) {
                try self.checkCtorFieldsMatchDecl(ii, b);
                return;
            }
            if (std.mem.eql(u8, b.name, "*")) return;
        }
        try self.reporter.addErrorAtLocationWithHint(
            .KORU021,
            ii.location,
            "tor '{s}' has no branch '{s}'",
            .{ name, ii.value.branch_name },
            "declared branches are: {s}",
            .{branchNameList(&names_buf, decl)},
        );
    }

    /// KORU030: a record-payload branch constructor supplies every declared
    /// payload field and no field the payload does not declare. The
    /// branch-name wall above passes `=> ok { c: 3, d: 4 }` against
    /// `| ok { a: i64, b: i64 }` because `ok` is declared — the field set is
    /// the same membership test one level down. Unchecked, the disagreement
    /// reached Zig as `no field named 'c'` (or `missing struct field`)
    /// against output_emitted.zig (510_130).
    ///
    /// Payload classes this says nothing about: wildcard (`| ok *`) takes any
    /// constructor; identity (`| ok T`, one `__type_ref` field) and void
    /// (`| ok`) take no `{ ... }` field list — those mismatches are the
    /// plain/fields form walls' business, not this one's. A record payload
    /// has 2+ named fields (single-field records refuse at declaration) and
    /// no defaults (the decl-side wall rules "every constructor supplies the
    /// field explicitly"), so the legal set is exactly the declared names.
    fn checkCtorFieldsMatchDecl(
        self: *FlowChecker,
        ii: *const ast.ImmediateImpl,
        branch: *const ast.Branch,
    ) anyerror!void {
        if (ii.value.plain_value != null) return;
        if (branch.payload.is_wildcard) return;
        const declared = branch.payload.fields;
        if (declared.len == 0) return;
        if (declared.len == 1 and std.mem.eql(u8, declared[0].name, "__type_ref")) return;

        var fnames_buf: [512]u8 = undefined;
        for (ii.value.fields) |cf| {
            var found = false;
            for (declared) |df| {
                if (std.mem.eql(u8, df.name, cf.name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try self.reporter.addErrorAtLocationWithHint(
                    .KORU030,
                    ii.location,
                    "constructor field '{s}' is not a field of branch '{s}' (payload fields: {s})",
                    .{ cf.name, branch.name, fieldNameList(&fnames_buf, declared) },
                    "a record-payload constructor supplies every declared field and no others",
                    .{},
                );
            }
        }
        for (declared) |df| {
            var found = false;
            for (ii.value.fields) |cf| {
                if (std.mem.eql(u8, cf.name, df.name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try self.reporter.addErrorAtLocationWithHint(
                    .KORU030,
                    ii.location,
                    "branch '{s}' declares payload field '{s}' the constructor does not supply — every constructor supplies the field explicitly",
                    .{ branch.name, df.name },
                    "add '{s}: <value>' to the constructor",
                    .{df.name},
                );
            }
        }
    }

    /// KORU095 (610_007, ruled 2026-09-05): borrows flow down, never up. A
    /// `-> string` bare return whose expression projects a Koru String
    /// parameter's memory (`s.data`) hands back a borrow the owner can
    /// invalidate by discharge OR mutation — every String mutator reallocs
    /// with the owner alive — and nothing tracks it. Refuse at the declaration.
    ///
    /// Gate is deliberately narrow: the declared return must be bare `string`
    /// (`len`'s `-> s.data.len` is a usize scalar and lives), the projection
    /// must root DIRECTLY at an input parameter, and that parameter must be a
    /// Koru string type (`string` / `String`, with `*`/`?`/`!` and phantoms
    /// stripped). Literals, calls (checked at the callee's own declaration),
    /// and bare bindings (moves, policed by KORU030) pass through. A
    /// projection laundered through a local is the same aliasing wall
    /// lifetimes would need — knowingly out of scope; the ban removes the
    /// manufacture, not every laundering.
    ///
    /// Foreign presence claims (`f: *File`, `f.path`) are host substance —
    /// Koru does not discharge or realloc them. The syntactic `param.field`
    /// over-approximation was stealing the backend foreign-deref check
    /// (667_004/006 name the missing field; 667_005 waves a present one
    /// through to host linkage). Those stay the shape checker's.
    fn checkBareReturnOwnsPayload(self: *FlowChecker, ii: *const ast.ImmediateImpl, decl: *const ast.EventDecl, name: []const u8) anyerror!void {
        const want = decl.return_type orelse return;
        if (!std.mem.eql(u8, want, "string")) return;
        const pv = ii.value.plain_value orelse return;
        const expr = std.mem.trim(u8, pv, " \t");
        var i: usize = 0;
        while (i < expr.len and (std.ascii.isAlphanumeric(expr[i]) or expr[i] == '_' or expr[i] == '-')) : (i += 1) {}
        if (i == 0 or i >= expr.len or expr[i] != '.') return;
        const root = expr[0..i];
        var param_type: ?[]const u8 = null;
        for (decl.input.fields) |f| {
            if (std.mem.eql(u8, f.name, root)) {
                param_type = f.type;
                break;
            }
        }
        const ptype = param_type orelse return;
        if (!paramTypeIsKoruString(ptype)) return;
        try self.reporter.addErrorAtLocationWithHint(
            .KORU095,
            ii.location,
            "tor '{s}' returns a borrow of its parameter '{s}' (`{s}`) — borrows flow down, never up; a `-> string` return must own what it carries",
            .{ name, root, expr },
            "copy it into an owned String and return the handle (*String<view!>), or take the handle at the consumer instead of reading (610_007)",
            .{},
        );
    }

    /// Comma-joined declared branch names, into a caller-owned stack buffer —
    /// this runs only on the refusal path, where an allocation would have to be
    /// freed by a caller that is about to return an error. Its twin with the
    /// same rule is shape_checker.declaredBranchNames (neither module may host
    /// the other's helper), which carries the test for both: THIS module's
    /// inline tests are outside `zig build test` (no target roots it and no
    /// refAllDecls pulls it in — measured 2026-09-17), so a test written here
    /// would not run.
    fn branchNameList(buf: []u8, decl: *const ast.EventDecl) []const u8 {
        return errors.nameListInto(buf, decl.branches);
    }

    /// Same list, over a declared payload's field names.
    fn fieldNameList(buf: []u8, fields: []const ast.Field) []const u8 {
        return errors.nameListInto(buf, fields);
    }


    /// Shared by flow-nested branch constructors AND `immediate_impl` items
    /// (the `~event -> expr` bare-return impl parses as its own item kind,
    /// carrying the produce expression in `plain_value`).
    fn checkBranchConstructorPurity(self: *FlowChecker, bc: *const ast.BranchConstructor, location: errors.SourceLocation) anyerror!void {
        if (bc.plain_value) |pv| {
            if (self.exprTextHasCall(pv)) {
                const surface = if (bc.is_bare_return) "a produce (`->`) expression" else "a branch-constructor value";
                try self.reportCallInExpression(surface, location);
            }
        }
        for (bc.fields) |*field| {
            if (field.expression_str) |es| {
                if (self.exprTextHasCall(es)) {
                    var buf: [256]u8 = undefined;
                    const surface = std.fmt.bufPrint(&buf, "field '{s}'", .{field.name}) catch "a field expression";
                    try self.reportCallInExpression(surface, location);
                }
            }
        }
    }

    fn checkInvocationArgsPurity(self: *FlowChecker, inv: *const ast.Invocation, location: errors.SourceLocation) anyerror!void {
        if (inv.inserted_by_tap) return;
        // `capture { ... }` / `captured { ... }` carry their brace payload as a
        // single Source-typed arg — but that source is a FIELD-EXPRESSION LIST,
        // not an opaque code block, so the wall parses and judges it. (The
        // general contract — a transform declaring whether its Source payload
        // is expression-shaped — is an open design item; these two are the
        // shipped constructs that need it today.)
        const segs = inv.path.segments;
        const last_seg: []const u8 = if (segs.len > 0) segs[segs.len - 1] else "";
        const is_capture_family = std.mem.eql(u8, last_seg, "capture") or std.mem.eql(u8, last_seg, "captured");
        // The Expression-field exemption in checkArgPurity is only sound for a
        // genuine QUOTING proc (text handed over as inert data). A `|template|`
        // proc splices its Expression field's text verbatim into emitted code
        // — if/for's `expr` condition executes there — so template targets do
        // NOT get the exemption (see checkArgPurity + invocationResolvesToTemplateProc).
        const allow_expression_exemption = !self.invocationResolvesToTemplateProc(&inv.path);
        for (inv.args) |*arg| {
            if (arg.source_value) |sv| {
                if (is_capture_family) try self.checkCaptureFieldsPurity(sv.text, location);
                continue;
            }
            try self.checkArgPurity(arg, location, allow_expression_exemption);
        }
    }

    /// Judge a capture-family brace payload: `acc: <expr>, n: <expr>` — split
    /// on top-level commas, take the text after each field's first `:`, and
    /// run the one admission predicate on it.
    fn checkCaptureFieldsPurity(self: *FlowChecker, source_text: []const u8, location: errors.SourceLocation) anyerror!void {
        var depth: i32 = 0;
        var in_str = false;
        var start: usize = 0;
        var i: usize = 0;
        while (i <= source_text.len) : (i += 1) {
            const at_end = i == source_text.len;
            if (!at_end) {
                const c = source_text[i];
                if (c == '"' and (i == 0 or source_text[i - 1] != '\\')) {
                    in_str = !in_str;
                    continue;
                }
                if (in_str) continue;
                if (c == '(' or c == '[' or c == '{') {
                    depth += 1;
                    continue;
                }
                if (c == ')' or c == ']' or c == '}') {
                    depth -= 1;
                    continue;
                }
                if (c != ',' or depth != 0) continue;
            }
            const field = std.mem.trim(u8, source_text[start..i], " \t\n");
            start = i + 1;
            const colon = std.mem.indexOfScalar(u8, field, ':') orelse continue;
            const name = std.mem.trim(u8, field[0..colon], " \t");
            const vtext = std.mem.trim(u8, field[colon + 1 ..], " \t\n");
            if (self.exprTextHasCall(vtext)) {
                var buf: [256]u8 = undefined;
                const surface = std.fmt.bufPrint(&buf, "captured field '{s}'", .{name}) catch "a captured field";
                try self.reportCallInExpression(surface, location);
            }
        }
    }

    fn checkArgPurity(self: *FlowChecker, arg: *const ast.Arg, location: errors.SourceLocation, allow_expression_exemption: bool) anyerror!void {
        // Source-typed arguments are opaque code blocks by design (the
        // metaprogramming surface) — the wall does not judge them. (Capture-
        // family sources are handled field-wise in checkInvocationArgsPurity.)
        if (arg.source_value != null) return;
        // Declared-Expression parameters are the comptime QUOTING surface —
        // BUT ONLY for a genuine quoting proc: the text is captured verbatim
        // and handed to a normal proc as inert []const u8 DATA, never executed
        // in this flow (210_036/210_046 pin that verbatim-capture contract).
        // A `[template]` proc is different in kind: its Expression field's
        // text is SPLICED VERBATIM INTO THE EMITTED CODE and DOES execute
        // there (if/for's zero-overhead `expr` condition — control.kz). A call
        // hiding in that text is exactly as illegal as one in a nested
        // condition, so the exemption must not apply to template targets —
        // `allow_expression_exemption` is false for those (see
        // invocationResolvesToTemplateProc), keeping root-position if/for
        // conditions scanned identically to nested ones.
        if (arg.expression_value != null and allow_expression_exemption) return;
        if (self.exprTextHasCall(arg.value)) {
            var buf: [256]u8 = undefined;
            const surface = std.fmt.bufPrint(&buf, "argument '{s}'", .{arg.name}) catch "an argument";
            try self.reportCallInExpression(surface, location);
        }
    }

    /// A tor's field defaults are expression carriers that live on the
    /// declaration, not inside a flow — the emitter splices the default text
    /// verbatim into the Input/Output struct, so a call hiding in one is
    /// exactly as illegal as one in an invocation argument.
    fn checkFieldDefaultsPurity(self: *FlowChecker, ev: *const ast.EventDecl) anyerror!void {
        // EventDecl.location is authored (user) coordinates; the reporter's
        // classifyLine expects parser coordinates.
        var decl_loc = ev.location;
        decl_loc.line += self.reporter.injection_line_count;
        for (ev.input.fields) |*field| {
            const dflt = field.default orelse continue;
            // Source- and Expression-typed fields are opaque/verbatim surfaces
            // by design — same exemptions as checkArgPurity.
            if (field.is_source or field.is_expression) continue;
            if (self.exprTextHasCall(dflt)) {
                var buf: [256]u8 = undefined;
                const surface = std.fmt.bufPrint(&buf, "field default '{s}'", .{field.name}) catch "a field default";
                try self.reportCallInExpression(surface, decl_loc);
            }
        }
        // `-> { x: T = <expr>, ... }` record returns carry defaults inside the
        // type text itself — the emitter splices the record verbatim into the
        // Output struct. Parse the fields and scan each `= <expr>` tail.
        if (ev.return_type) |rt| {
            try self.checkReturnRecordDefaults(rt, decl_loc);
        }
    }

    /// `anytype` is a Zig parameter qualifier, not a type — on a tor field it
    /// is spliced into the emitted Input struct where Zig's grammar wants a
    /// type expression, and the refusal surfaced as KORU207 inside generated
    /// code. Generics stay a comptime codegen mechanism (the type-system
    /// ruling of 2026-06-13: no parametric grammar for tor params), so a
    /// field names a concrete type. The scan is word-bounded so `anytypeof`
    /// or a host type merely containing the letters does not trip it.
    fn checkTorParamTypes(self: *FlowChecker, ev: *const ast.EventDecl) anyerror!void {
        var decl_loc = ev.location;
        decl_loc.line += self.reporter.injection_line_count;
        for (ev.input.fields) |*field| {
            if (!typeTextHasAnytype(field.type)) continue;
            try self.reporter.addErrorAtLocation(
                .KORU213,
                decl_loc,
                "tor field '{s}' declares '{s}' — `anytype` is a parameter qualifier, not a type; tor params take concrete types (parametric generics are comptime codegen, not a field grammar)",
                .{ field.name, field.type },
            );
        }
        // The return type lands in the same emitted struct position —
        // `-> anytype` leaked KORU207 identically (probed 2026-11-11).
        if (ev.return_type) |rt| {
            if (typeTextHasAnytype(rt)) {
                try self.reporter.addErrorAtLocation(
                    .KORU213,
                    decl_loc,
                    "tor return type '{s}' — `anytype` is a parameter qualifier, not a type; tors return concrete types (parametric generics are comptime codegen, not a type grammar)",
                    .{rt},
                );
            }
        }
    }

    /// Scan the `= <expr>` tails of a `-> { ... }` record return type.
    fn checkReturnRecordDefaults(self: *FlowChecker, return_type: []const u8, location: errors.SourceLocation) anyerror!void {
        var rt = std.mem.trim(u8, return_type, " \t\r\n");
        // Peel prefixes that can precede a record type: ?{..}, *{..}, []{..}
        // — the same list checkRecordTextBindOnce peels in main.zig.
        while (rt.len > 0 and (rt[0] == '?' or rt[0] == '*')) rt = rt[1..];
        while (std.mem.startsWith(u8, rt, "[]")) rt = rt[2..];
        if (rt.len < 2 or rt[0] != '{' or rt[rt.len - 1] != '}') return;
        const fields = struct_literal.parseFields(self.allocator, rt) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            // Every other parse error (NotAStruct, DuplicateField, …) means
            // the record text is malformed — the shape checker and PARSE010
            // report that; there is no field list here for this wall to scan.
            return;
        };
        for (fields) |field| {
            const split = struct_literal.splitTypeDefault(field.value);
            if (split.default) |d| {
                if (self.exprTextHasCall(d)) {
                    try self.reportCallInExpression("a return-field default", location);
                }
            }
        }
    }

    /// KORU110: visit every invocation in `flow` (top-level + nested) and verify
    /// the resolution rule. After Phase 1 of MULTI_VARIANT_PLAN, bare ~proc
    /// declarations are parseable but unresolvable — only |variant-tagged
    /// procs participate in resolution.
    fn validateInvocationResolution(self: *FlowChecker, flow: *const ast.Flow) !void {
        try self.checkInvocationVariants(flow.inv(), flow.location);
        for (flow.body.continuations) |*cont| {
            try self.checkContinuationInvocations(cont);
        }
    }

    fn checkContinuationInvocations(self: *FlowChecker, cont: *const ast.Continuation) !void {
        if (cont.node) |node| {
            if (node == .invocation) {
                try self.checkInvocationVariants(&node.invocation, cont.location);
            }
        }
        for (cont.continuations) |*nested| {
            try self.checkContinuationInvocations(nested);
        }
    }

    /// Emit KORU110 if every matching ~proc for this invocation's path is bare
    /// (target == null). Abstract events ([abstract] annotation) are exempt —
    /// they use a distinct override mechanism whose interaction with variants
    /// is a separate design decision (see docs/MULTI_VARIANT_PLAN.md).
    fn checkInvocationVariants(self: *FlowChecker, inv: *const ast.Invocation, location: errors.SourceLocation) !void {
        const items = self.ast_items orelse return;

        // Exempt abstract events: resolution flows through the abstract-override
        // mechanism, not direct proc dispatch.
        if (self.findEventDecl(&inv.path)) |event_decl| {
            if (event_decl.hasAnnotation("abstract")) return;
            // A call-site |variant on a [transform] decl is transform INPUT —
            // the transform reads it to select the artifact pipeline
            // (std/kernel:self|mlir, const|template|js); on a [norun] decl it
            // is declaration metadata collectors read off the AST (310_138).
            // Neither emits a handler__<variant> call, so the proc-target
            // wall below does not apply.
            if (event_decl.hasAnnotation("transform")) return;
            if (event_decl.hasAnnotation("norun")) return;
        }

        var has_match = false;
        var has_variant_proc = false;
        var declared_targets = std.ArrayList([]const u8){};
        defer declared_targets.deinit(self.allocator);

        for (items) |*item| {
            switch (item.*) {
                .proc_decl => |*proc| {
                    if (!pathSegmentsEqual(inv.path.segments, proc.path.segments)) continue;
                    has_match = true;
                    if (proc.target) |t| {
                        has_variant_proc = true;
                        try declared_targets.append(self.allocator, t);
                    }
                },
                .module_decl => |*module| {
                    for (module.items) |*mod_item| {
                        if (mod_item.* != .proc_decl) continue;
                        const proc = mod_item.proc_decl;
                        if (!pathSegmentsEqual(inv.path.segments, proc.path.segments)) continue;
                        has_match = true;
                        if (proc.target) |t| {
                            has_variant_proc = true;
                            try declared_targets.append(self.allocator, t);
                        }
                    }
                },
                else => {},
            }
        }

        // KORU177: an explicit |variant on the call must name a declared proc
        // target. Without this wall the emitter writes `handler__<variant>`
        // against a body that was never declared and the miss surfaces as a
        // Zig backend 'no member' error naming a mangled string the user
        // never wrote (370_015's sibling: `f|zig(gdoot)` misspelling).
        if (inv.variant) |v| {
            var found = false;
            for (declared_targets.items) |t| {
                if (std.mem.eql(u8, t, v)) {
                    found = true;
                    break;
                }
            }
            // Only when variant-tagged procs exist at all — an all-bare-proc
            // call is already KORU110's teaching error; stacking a second
            // refusal on it would report the same fault twice.
            if (!found and has_variant_proc) {
                var name_buf = std.ArrayList(u8){};
                defer name_buf.deinit(self.allocator);
                for (inv.path.segments, 0..) |seg, i| {
                    if (i > 0) try name_buf.append(self.allocator, '.');
                    try name_buf.appendSlice(self.allocator, seg);
                }
                var variants_buf = std.ArrayList(u8){};
                defer variants_buf.deinit(self.allocator);
                for (declared_targets.items, 0..) |t, i| {
                    if (i > 0) try variants_buf.appendSlice(self.allocator, ", ");
                    try variants_buf.appendSlice(self.allocator, t);
                }
                try self.reporter.addErrorWithHint(
                    .KORU177,
                    location.line,
                    location.column,
                    "'{s}' is called with variant |{s}, but no ~proc declares that target",
                    .{ name_buf.items, v },
                    "declared variants: {s} — the |variant tag is opaque text and must match a `~proc {s}|<target> {{ ... }}` verbatim",
                    .{ variants_buf.items, name_buf.items },
                );
            }
            // Documentary variants (`|english`) render the contract as prose
            // under `koruc <file> english` — they declare no callable body, so
            // a call site names a representation, not an implementation.
            // Refuse here rather than let the prose leak into Zig emission.
            // Only when the target IS declared — an undeclared |english is
            // already KORU177's fault and must not double-report.
            if (found and std.mem.eql(u8, v, "english")) {
                var name_buf = std.ArrayList(u8){};
                defer name_buf.deinit(self.allocator);
                for (inv.path.segments, 0..) |seg, i| {
                    if (i > 0) try name_buf.append(self.allocator, '.');
                    try name_buf.appendSlice(self.allocator, seg);
                }
                try self.reporter.addErrorWithHint(
                    .KORU217,
                    location.line,
                    location.column,
                    "'{s}' is called with variant |english — a documentary variant renders the contract as prose and has no callable body",
                    .{name_buf.items},
                    "read the spec with `koruc <file> english`; call a runnable variant instead (zig, llvm, mlir, lean, ...)",
                    .{},
                );
            }
        }

        if (has_match and !has_variant_proc) {
            // Build a dotted event name for the diagnostic
            var name_buf = std.ArrayList(u8){};
            defer name_buf.deinit(self.allocator);
            for (inv.path.segments, 0..) |seg, i| {
                if (i > 0) try name_buf.append(self.allocator, '.');
                try name_buf.appendSlice(self.allocator, seg);
            }
            const event_name = name_buf.items;

            try self.reporter.addErrorWithHint(
                .KORU110,
                location.line,
                location.column,
                "tor '{s}' is called but its ~proc declaration has no |variant tag — bare procs are unresolvable",
                .{event_name},
                "tag the proc with a host: `~proc {s}|zig {{ ... }}` (or another host like |gpu, |js)",
                .{event_name},
            );
        }
    }

    /// Does the branch this continuation handles carry a CLEANUP OBLIGATION
    /// (`| ok *Handle<open!>`)? `parent_path` is the invocation these branches
    /// hang off — null where the walk cannot name it, which reads as "no", so
    /// the check stays on by default.
    ///
    /// Unions cannot carry `!` (phantom_parser rejects a union member with the
    /// production marker), and a state variable never does, so `.concrete` is
    /// the only prong that can answer yes.
    fn branchPayloadCarriesObligation(
        self: *FlowChecker,
        parent_path: ?*const ast.DottedPath,
        branch_name: []const u8,
    ) bool {
        const path = parent_path orelse return false;
        const decl = self.findEventDecl(path) orelse return false;
        for (decl.branches) |branch| {
            if (!std.mem.eql(u8, branch.name, branch_name)) continue;
            for (branch.payload.fields) |field| {
                const phantom_str = field.phantom orelse continue;
                var phantom = phantom_parser.PhantomState.parse(self.allocator, phantom_str) catch continue;
                defer phantom.deinit(self.allocator);
                if (phantom == .concrete and phantom.concrete.requires_cleanup) return true;
            }
            return false;
        }
        return false;
    }

    fn validateBindingUsage(
        self: *FlowChecker,
        cont: *const ast.Continuation,
        root_transform: bool,
        parent_path: ?*const ast.DottedPath,
    ) !void {
        // A transform-grafted/consumed subtree carries synthesized structure,
        // not user syntax — its bindings were the transform's data and were
        // validated by the transform itself. Same short-circuit the other
        // structural checks apply to the flag.
        if (cont.is_transformed_subtree) return;

        // If this continuation has a binding (other than _ or _auto_*), check if it's used
        // Bindings starting with _ are explicit discards or synthetic bindings from auto-discharge
        if (cont.binding) |binding| {
            if (!std.mem.startsWith(u8, binding, "_")) {
                // A binding is validated in EXACTLY ONE mode, never both:
                //  - frontend: when its usage is visible on the unexpanded AST
                //    (the normal case — the original identifier is still present).
                //  - all: only when its usage is DEFERRED — invisible until after
                //    transforms run (a [transform] that consumes the binding during
                //    its rewrite, or a template/scope construct).
                // Re-checking an already-frontend-validated binding in `all` mode is
                // what produced false KORU100s: by then the for/while template has
                // renamed the loop variable to `__koru_item` and the capture write
                // has lowered to an `.assignment` that no longer carries the original
                // name, so the scan can't find a binding that is genuinely used
                // (AoC day18's Conway grid: `for r |> for c |> captured { g[r][c]: … }`).
                // The honest place to check a loop variable is frontend, on the
                // intact `.foreach`; `all` only owns the deferred bindings frontend
                // could not yet see.
                // A template-PROC binding (the loop variable of `for`/`while`) is
                // never reliably checkable here: the template renames it to
                // `__koru_item` and may hoist the body into a
                // `__koru_inline_scoped_N` function, so the original name is absent
                // post-expansion. Skip it in BOTH modes (a genuinely-unused loop var
                // is spelled `_`). [transform] DATA bindings are different — their
                // usage IS visible after the transform runs — so they keep the
                // frontend-defer / all-check split below.
                const is_template_proc = self.contNodeIsTemplateProc(cont);
                // An obligation-carrying payload (`| ok *Handle<open!>`) is
                // settled by auto-discharge, which INSERTS the disposal call —
                // and it runs in the BACKEND, while this check runs in the
                // FRONTEND. So the use KORU100 is hunting for does not exist
                // yet, and whether you may lean on auto-discharge came to
                // depend on an unrelated property of the next step: `print.ln`
                // downstream suppressed the check (its `expr: Expression` is
                // opaque captured syntax), an ordinary tor did not, and the
                // same program was legal or refused by that alone.
                // Skip it in BOTH modes, the way a template-proc binding is
                // skipped: an obligation that never settles is already KORU030's,
                // and KORU030 says it better than "unused binding" does.
                const carries_obligation = self.branchPayloadCarriesObligation(parent_path, cont.branch);
                const deferred = root_transform or self.isDeferredBindingInvocation(cont);
                const skip_check = is_template_proc or carries_obligation or switch (self.mode) {
                    .frontend => deferred,
                    .all => !deferred,
                };

                if (!skip_check and !self.isBindingUsed(cont, binding) and !self.off_path_refs.contains(binding)) {
                    // A binding continued into a tor that declares NO input is
                    // structurally guaranteed unused: the thread has nowhere to
                    // land. Name the real cause instead of the generic
                    // "unused binding" (the void-input corner, 210_215).
                    var void_input_target: ?[]const u8 = null;
                    if (cont.node) |n| {
                        if (n == .invocation) {
                            if (self.findEventDecl(&n.invocation.path)) |event_decl| {
                                if (event_decl.input.fields.len == 0) {
                                    void_input_target = n.invocation.path.segments[n.invocation.path.segments.len - 1];
                                }
                            }
                        }
                    }
                    if (void_input_target) |target| {
                        try self.reporter.addError(
                            .KORU100,
                            cont.location.line,
                            cont.location.column,
                            "binding '{s}' has nowhere to go — the continuation target '{s}' takes no input",
                            .{ binding, target },
                        );
                    } else {
                        // ERROR: Unused binding
                        try self.reporter.addErrorWithHint(
                            .KORU100,
                            cont.location.line,
                            cont.location.column,
                            "unused binding '{s}'",
                            .{binding},
                            "discard the binding using `_` if not needed",
                            .{},
                        );
                    }
                }
            }
        }

        // A produce literal (`{ f }` after the binding) feeds fields INTO an
        // effect arm's firing call — `! each i { double: i * 2 }`. On a `|`
        // outcome arm there is no call to feed: the arm RECEIVES its payload.
        // `| packed _ { a }` parsed it anyway — the peel skipped, `_.field`
        // debts went unjudged, and emit bound the scalar twice
        // (koru-arm-bind-destructure-coexist). Destructure is unaffected —
        // `{ a }` directly after the branch name is `cont.destructure`, a
        // different field entirely.
        if (cont.produce.len > 0 and cont.kind != .effect) {
            try self.reporter.addErrorWithHint(
                .KORU030,
                cont.location.line,
                cont.location.column,
                "produce literal on a '|' outcome arm — it receives its payload, it does not produce fields into a call",
                .{},
                "produce literals belong on '!' effect arms (`! each i {{ f: expr }}`); on an outcome arm, destructure the payload instead (`| packed {{ a }}`)",
                .{},
            );
        }

        // Destructured fields are bindings too: each named field must be
        // used (or spelled `_` to discard the slot). Same deferred-binding
        // skip as above — transform/scope constructs consume bindings later.
        // The `.all` arm mirrors the arm-binding check: deferral is computed
        // on the post-transform tree, where a consumed transform/template
        // node no longer resolves — `deferred` reads false and the check
        // skips, exactly as it does for `cont.binding`. Checking deferred
        // destructures here instead would scan a subtree the sweep/template
        // transplant already emptied and lie KORU100 (sweep-boundary
        // destructure, koru100-false-unused-sweep-boundary).
        if (cont.destructure.len > 0) {
            const is_template_proc = self.contNodeIsTemplateProc(cont);
            const deferred = root_transform or self.isDeferredBindingInvocation(cont);
            const skip_check = is_template_proc or switch (self.mode) {
                .frontend => deferred,
                .all => !deferred,
            };
            // A transform may consume the use of a field but leave the
            // annotated request behind. Check every surviving request
            // after transformation, independently of the KORU100 gate.
            if (self.mode == .all or !deferred)
                try self.refuseIgnoredDestructureAnnotations(cont, cont.destructure);
            if (!skip_check)
                try self.validateDestructureUsage(cont, cont.destructure);
        }

        // Bind-position destructure (`~f(): { name, age } |> ...`) is the same
        // rule: each NAMED return-destructure field must be used downstream (or
        // spelled `_`). It lives on the invocation, not cont.destructure — the
        // bind-site twin of the branch-payload check above.
        if (cont.node) |bn| {
            if (bn == .invocation and bn.invocation.return_destructure.len > 0) {
                const skip_check = self.mode == .frontend and self.isDeferredBindingInvocation(cont);
                if (!skip_check) {
                    try self.refuseIgnoredDestructureAnnotations(cont, bn.invocation.return_destructure);
                    try self.validateReturnDestructureUsage(cont, bn.invocation.return_destructure);
                }
            }
        }

        // Recursively check nested continuations. If THIS continuation's node is
        // a [transform] / template proc, its BRANCH continuations carry that
        // transform's arm bindings — their usage is invisible until the transform
        // runs (moved into a generated body, e.g. std/store:sweep's projection →
        // its sweepbody), so defer them to `all` mode exactly as a flow whose ROOT
        // is a transform. This is the nested-position twin of flowRootIsTransform:
        // a transform in continuation position (a `sweep`/`query`-shaped read
        // inside a `! draw`/loop body) otherwise loses the deferral and
        // false-positives KORU100 on projection fields that ARE used downstream.
        const child_deferred = root_transform or self.isDeferredBindingInvocation(cont);

        // The bind-position twin of the arm binding checked above.
        try self.validateReturnBindingUsage(cont, child_deferred);

        // This continuation's node is what ITS branches hang off — the nested
        // twin of the flow head above.
        const own_path: ?*const ast.DottedPath = if (cont.node) |*n|
            (if (n.* == .invocation) &n.invocation.path else null)
        else
            null;

        for (cont.continuations) |*nested| {
            try self.validateBindingUsage(nested, child_deferred, own_path);
        }

        // Also check inside ForeachNode and ConditionalNode branches
        if (cont.node) |node| {
            if (node == .foreach) {
                for (node.foreach.branches) |*branch| {
                    for (branch.body) |*body_cont| {
                        try self.validateBindingUsage(body_cont, child_deferred, null);
                    }
                }
            } else if (node == .conditional) {
                for (node.conditional.branches) |*branch| {
                    for (branch.body) |*body_cont| {
                        try self.validateBindingUsage(body_cont, child_deferred, null);
                    }
                }
            }
        }
    }

    /// KORU105 — the arm-from-nothing wall (ruled 2026-07-12, std/parser
    /// walk). A terminal `|` branch with no body cannot carry nested
    /// branches: branches hang off a thing that PICKS — an invocation
    /// dispatching, an effect being resumed — and a bodiless arm picks
    /// nothing. The parser nests continuations purely by indentation, so
    /// without this wall the shape parses and drifts through the passes
    /// ungoverned (transforms comptiming over parser-tolerated-but-unruled
    /// AST is the failure this guards). Effect `!` arms are exempt: their
    /// nested `|` arms are the resume sum (400_133 pins the flow-site use;
    /// 210_134 pins decl flatness — and the recursion below still walks
    /// resume arms, so a bodiless resume arm nesting deeper is caught).
    /// Transform-grafted subtrees carry the usual exemption.
    fn validateBranchesHangOffPickers(self: *FlowChecker, cont: *const ast.Continuation) anyerror!void {
        if (cont.is_transformed_subtree) return;
        if (cont.kind == .terminal and cont.node == null and cont.continuations.len > 0) {
            try self.reporter.addErrorWithHint(
                .KORU105,
                cont.location.line,
                cont.location.column,
                "nested branches under bodiless branch '{s}' — nothing picks a branch here",
                .{cont.branch},
                "branches continue from something that picks: give this branch a body (`|> event(...)`) and nest the branches under that invocation",
                .{},
            );
            return;
        }
        for (cont.continuations) |*nested| {
            try self.validateBranchesHangOffPickers(nested);
        }
    }

    /// True when the flow's ROOT invocation is a [transform] event — the arms
    /// of such a flow are the transform's INPUT DATA (pattern branches, rule
    /// declarations), and their bindings are consumed by the rewrite, not by
    /// user code the frontend can see.
    fn flowRootIsTransform(self: *FlowChecker, flow: *const ast.Flow) bool {
        const hn = flow.body.node orelse return false;
        if (hn != .invocation) return false;
        if (self.findEventDecl(&hn.invocation.path)) |event_decl| {
            if (annotation_parser.hasPart(event_decl.annotations, "transform")) return true;
        }
        return false;
    }

    /// True when the continuation's own node is an invocation resolving to a
    /// `[template]` proc — the loop-variable/template-binding skip both
    /// KORU100 sites share (arm binding and destructure fields).
    fn contNodeIsTemplateProc(self: *FlowChecker, cont: *const ast.Continuation) bool {
        const n = cont.node orelse return false;
        return n == .invocation and self.invocationResolvesToTemplateProc(&n.invocation.path);
    }

    /// Check if a continuation's node is an invocation whose binding usage isn't
    /// determinable at frontend time — a `[transform]` (binding consumed during
    /// rewrite) or a `|template|` proc (the binding's only use is spliced in by
    /// the template at render-time, in a later pass, so it's invisible here;
    /// scope-suspended bindings discharged by auto_discharge are this case too).
    /// In both, a frontend "unused binding" verdict would be premature.
    fn isDeferredBindingInvocation(self: *FlowChecker, cont: *const ast.Continuation) bool {
        const node = cont.node orelse return false;
        if (node != .invocation) return false;

        const inv = node.invocation;

        if (self.findEventDecl(&inv.path)) |event_decl| {
            if (annotation_parser.hasPart(event_decl.annotations, "transform")) return true;
        }

        return self.invocationResolvesToTemplateProc(&inv.path);
    }

    /// True if `path` resolves to a proc carrying the `[template]` ANNOTATION
    /// (the declaration kind lives in the bracket, never the variant slot —
    /// ruling 2026-08-16). The proc body is a template rendered in a later
    /// pass, so any binding it consumes is not yet visible to the frontend
    /// unused-binding check. Matches on the path's last segment — sufficient
    /// for the single-module programs this guards.
    fn invocationResolvesToTemplateProc(self: *FlowChecker, path: *const ast.DottedPath) bool {
        const items = self.ast_items orelse return false;
        if (path.segments.len == 0) return false;
        const target_name = path.segments[path.segments.len - 1];

        const isTemplateProc = struct {
            fn check(pd: *const ast.ProcDecl) bool {
                for (pd.annotations) |ann| {
                    if (std.mem.eql(u8, ann, "template")) return true;
                }
                return false;
            }
        }.check;

        const matchProc = struct {
            fn check(proc_items: []const ast.Item, name: []const u8, isTmpl: anytype) bool {
                for (proc_items) |*item| {
                    switch (item.*) {
                        .proc_decl => |*pd| {
                            if (pd.path.segments.len == 0) continue;
                            const pd_name = pd.path.segments[pd.path.segments.len - 1];
                            if (std.mem.eql(u8, pd_name, name) and isTmpl(pd)) return true;
                        },
                        .module_decl => |*md| {
                            if (check(md.items, name, isTmpl)) return true;
                        },
                        else => {},
                    }
                }
                return false;
            }
        }.check;

        return matchProc(items, target_name, isTemplateProc);
    }

    /// Check if a flow's top-level invocation is a transform event (like ~tap)
    /// Transform flows use fan-out semantics: multiple handlers for the same branch all fire
    /// A tap declaration parses as a plain flow invoking the library event
    /// `tap` (parser.zig: taps are a library feature); this is how the wall
    /// recognizes one before the transform system has claimed it. The path may
    /// already carry the declaring module as qualifier (source-module
    /// population runs before this check), so only the segments decide.
    fn flowIsTapDecl(flow: *const ast.Flow) bool {
        const path = &flow.inv().path;
        return path.segments.len == 1 and
            std.mem.eql(u8, path.segments[0], "tap");
    }

    fn isTransformFlow(self: *FlowChecker, flow: *const ast.Flow) bool {
        // Look up the event declaration for the flow's invocation
        if (self.findEventDecl(&flow.inv().path)) |event_decl| {
            return annotation_parser.hasPart(event_decl.annotations, "transform");
        }
        return false;
    }

    /// KORU175 — a destructure entry's prefix annotation is a REQUEST
    /// (`ast.DestructureField.annotations`), and every consumer must honor or
    /// refuse it, never silently ignore it. Reaching this check means no
    /// transform claimed the subtree (the deferred-binding skip above is what
    /// lets store's query arm own `[row]`/`[ordinal]`/`[id]`); the generic
    /// emit path implements no annotation, so any that survive here are
    /// refused rather than dropped. Nested sub-shapes recurse.
    fn refuseIgnoredDestructureAnnotations(self: *FlowChecker, cont: *const ast.Continuation, fields: []const ast.DestructureField) anyerror!void {
        for (fields) |f| {
            if (f.annotations.len > 0) {
                try self.reporter.addErrorWithHint(
                    .KORU175,
                    cont.location.line,
                    cont.location.column,
                    "destructure annotation '[{s}]' on '{s}' has no consumer here — annotations are requests a transform implements; nothing on this path reads them",
                    .{ f.annotations[0], f.name },
                    "drop the annotation, or put the destructure on a consumer that implements it (std/store's query arm owns [row]/[ordinal]/[id])",
                    .{},
                );
            }
        }
    }

    /// KORU100 for destructured fields: every bound name must be used in
    /// the continuation's body. Paths are flat — every entry is a leaf.
    /// Bind-position destructure usage check (`~f(): { name, age } |> ...`).
    /// Unlike a branch payload, the destructure DECLARATION lives on the same
    /// node whose result flows downstream, so usage must be searched in the
    /// continuations ONLY — searching the declaring node would count the
    /// declaration itself as a use (a self-reference false positive that let an
    /// unused field slip through).
    fn validateReturnDestructureUsage(self: *FlowChecker, cont: *const ast.Continuation, fields: []const ast.DestructureField) anyerror!void {
        if (cont.destructure_named) return; // declared shape, not projection
        for (fields) |f| {
            if (std.mem.startsWith(u8, f.name, "_")) continue;
            var used = false;
            for (cont.continuations) |*c| {
                if (self.continuationUsesBindingRecursive(c, f.name)) {
                    used = true;
                    break;
                }
            }
            if (!used) {
                try self.reporter.addErrorWithHint(
                    .KORU100,
                    cont.location.line,
                    cont.location.column,
                    "unused binding '{s}'",
                    .{f.name},
                    "discard the destructured field using `_` if not needed",
                    .{},
                );
            }
        }
    }

    fn validateDestructureUsage(self: *FlowChecker, cont: *const ast.Continuation, fields: []const ast.DestructureField) anyerror!void {
        if (cont.destructure_named) return; // declared shape, not projection
        for (fields) |f| {
            if (std.mem.startsWith(u8, f.name, "_")) continue;
            if (!self.isBindingUsed(cont, f.name)) {
                try self.reporter.addErrorWithHint(
                    .KORU100,
                    cont.location.line,
                    cont.location.column,
                    "unused binding '{s}'",
                    .{f.name},
                    "discard the destructured field using `_` if not needed",
                    .{},
                );
            }
        }
    }

    /// A chain bind (`event(args): x |> ...`) is the bind-position twin of a
    /// branch-arm binding, and an unused one means the same thing on either
    /// side of the pipe. It lives on the invocation as `return_binding`, not on
    /// `Continuation.binding`, which is why the arm check never saw it — the
    /// diagnostic's name promised "unused binding" while its implementation
    /// covered one spelling of it (510_110, 510_111).
    ///
    /// One exception, and it is not a softening. A bind carrying an obligation
    /// belongs to KORU030, whose message names both the resource and its
    /// disposer and is strictly the better sentence. Such a bind is also not
    /// dead in the first place: obligation enforcement keys off its presence,
    /// and stripping "dead" binds is what once switched that enforcement off
    /// wholesale ([[frag-obligation-enforcement-keys-off-return-binding]]).
    fn validateReturnBindingUsage(self: *FlowChecker, cont: *const ast.Continuation, deferred: bool) !void {
        const node = cont.node orelse return;
        if (node != .invocation) return;

        const binding = node.invocation.return_binding orelse return;
        // `_` and the auto-discharge synthetics are explicit discards.
        if (binding.len == 0 or std.mem.startsWith(u8, binding, "_")) return;

        // The obligation owns this one.
        if (self.findEventDecl(&node.invocation.path)) |event_decl| {
            if (event_decl.return_phantom != null) return;
        }

        // A template proc renames its binding during expansion, so the original
        // name is absent afterwards — the same skip the arm check applies.
        if (self.invocationResolvesToTemplateProc(&node.invocation.path)) return;

        // Validated in EXACTLY ONE mode, never both — same split as the arm
        // binding above: frontend owns bindings whose usage is visible on the
        // unexpanded AST, `all` owns the deferred ones it could not yet see.
        const skip_check = switch (self.mode) {
            .frontend => deferred,
            .all => !deferred,
        };
        if (skip_check) return;

        if (!self.isBindingUsed(cont, binding)) {
            try self.reporter.addErrorWithHint(
                .KORU100,
                cont.location.line,
                cont.location.column,
                "unused binding '{s}'",
                .{binding},
                "discard the binding using `_` if not needed",
                .{},
            );
        }
    }

    // =========================================================================
    // KORU106 — the no-shadowing wall.
    //
    // Koru forbids shadowing, and the pun machinery depends on it: "no
    // shadowing means the in-scope match is always unique — never ambiguous"
    // (ast_transform.zig). Nothing enforced it at the Koru level, so
    // `seed(): n |> bump(n): n` reached Zig as `redeclaration of local
    // constant 'n'` — a host error standing in for a language one, pointing
    // into a file the author never opened (210_173).
    //
    // SCOPE is the path from the flow root to the binding site: an ancestor's
    // bind is in scope, a SIBLING arm's is not (disjoint arms of the same
    // switch never see each other). Frontend mode only — the shape is visible
    // on the unexpanded AST, and post-transform trees carry synthesized names
    // this rule has no business judging.
    //
    // REACH is every binding an author writes: a CHAIN BIND (`event(args): x`)
    // and an ARM BINDING alike — a branch payload, an effect payload, a
    // destructured field.
    //
    // Sibling arms sharing a name are NOT shadowing and stay legal. `| lo x`
    // and `| hi x` are disjoint: only one fires, and neither can see the
    // other's binding. The depth-restore below is what makes that fall out —
    // each child recursion shrinks the scope back, so a sibling's bind is gone
    // before the next sibling's is noted. Nothing special-cases it.
    //
    // What this catches is genuine NESTING: `! item x |> classify(v: x)` with
    // `| lo x` inside that handler. The effect payload is still on the stack
    // when the capture binds, so the inner name hides the outer one. 800_002
    // pins that shape and its prose argued the opposite — that the two names
    // denote one value and the EMITTER should alpha-rename. Lars ruled against
    // it (2026-07-27): it is real shadowing and is refused. The Zig error it
    // used to leak — `capture 'x' shadows function parameter` — was a host
    // sentence standing in for a language one.
    // =========================================================================

    /// `reported` keeps one diagnostic per shadowed binding: a name reused three
    /// times down one chain is ONE problem the author fixes once, and the second
    /// and third sites produce a sentence identical to the first.
    const ScopedBind = struct { name: []const u8, line: usize, reported: bool = false };

    fn checkShadowing(self: *FlowChecker, cont: *const ast.Continuation, scope: *std.ArrayList(ScopedBind)) anyerror!void {
        if (cont.is_transformed_subtree) return;

        const depth = scope.items.len;
        defer scope.shrinkRetainingCapacity(depth);

        // An arm's own payload binding — `| ok x`, `! item x`. Noted BEFORE the
        // node, because the payload is produced upstream and is already live
        // when this continuation's own work happens. Siblings never collide:
        // the defer above restores the depth between them.
        if (cont.binding) |b| {
            try self.noteBind(scope, b, cont.location);
        }

        if (cont.node) |node| {
            if (node == .invocation) {
                const inv = node.invocation;
                // Synthesized call sites (taps, auto-discharge) name their own
                // temporaries; the author never wrote them.
                if (!inv.inserted_by_tap and !inv.from_opaque_tap and
                    !self.invocationResolvesToTemplateProc(&inv.path))
                {
                    if (inv.return_binding) |rb| {
                        try self.noteBind(scope, rb, cont.location);
                    }
                    for (inv.return_destructure) |f| {
                        try self.noteDestructure(scope, f, cont.location);
                    }
                }
            }
        }

        for (cont.continuations) |*child| {
            try self.checkShadowing(child, scope);
        }
    }

    fn noteDestructure(self: *FlowChecker, scope: *std.ArrayList(ScopedBind), f: ast.DestructureField, location: errors.SourceLocation) anyerror!void {
        try self.noteBind(scope, f.name, location);
    }

    fn noteBind(self: *FlowChecker, scope: *std.ArrayList(ScopedBind), name: []const u8, location: errors.SourceLocation) anyerror!void {
        // `_` discards and the compiler's own synthetics (`__koru_*`, `__thread*`)
        // are not names an author can collide with.
        if (name.len == 0 or name[0] == '_') return;

        for (scope.items) |*prior| {
            if (std.mem.eql(u8, prior.name, name)) {
                if (prior.reported) return;
                prior.reported = true;
                try self.reporter.addErrorWithHint(
                    .KORU106,
                    location.line,
                    location.column,
                    "'{s}' is already bound at line {d} — this bind would shadow it, and Koru has no shadowing",
                    .{ name, self.reporter.userLine(prior.line) },
                    "give the second bind a different name, or drop it and keep using the one already in scope",
                    .{},
                );
                return;
            }
        }
        try scope.append(self.allocator, .{ .name = name, .line = location.line });
    }

    const BorrowScopeBind = struct { name: []const u8, mutable: bool };

    fn hasMutableAnnotation(annotations: []const []const u8) bool {
        for (annotations) |ann| {
            if (std.mem.eql(u8, ann, "mutable")) return true;
        }
        return false;
    }

    /// The [mutable]-borrow walk (KORU107). Mirrors checkShadowing's scope
    /// discipline: an arm payload binding (`| ok x[mutable]`) is live when the
    /// continuation's own node runs; a `: bind` (`inv.return_binding`) scopes
    /// downstream only, so it is noted after the node's own args are checked.
    fn checkMutableBorrows(self: *FlowChecker, cont: *const ast.Continuation, scope: *std.ArrayList(BorrowScopeBind)) anyerror!void {
        if (cont.is_transformed_subtree) return;

        const depth = scope.items.len;
        defer scope.shrinkRetainingCapacity(depth);

        if (cont.binding) |b| {
            try scope.append(self.allocator, .{
                .name = b,
                .mutable = hasMutableAnnotation(cont.binding_annotations),
            });
        }

        if (cont.node) |node| {
            if (node == .invocation) {
                const inv = node.invocation;
                try self.checkMutableBorrowArgs(&inv, cont.location, scope);
                if (!inv.inserted_by_tap and !inv.from_opaque_tap) {
                    if (inv.return_binding) |rb| {
                        try scope.append(self.allocator, .{
                            .name = rb,
                            .mutable = hasMutableAnnotation(inv.return_binding_annotations),
                        });
                    }
                    for (inv.return_destructure) |f| {
                        try self.noteBorrowDestructure(scope, f);
                    }
                }
            }
        }

        for (cont.continuations) |*child| {
            try self.checkMutableBorrows(child, scope);
        }
    }

    fn noteBorrowDestructure(self: *FlowChecker, scope: *std.ArrayList(BorrowScopeBind), f: ast.DestructureField) anyerror!void {
        try scope.append(self.allocator, .{ .name = f.name, .mutable = hasMutableAnnotation(f.annotations) });
    }

    /// `&name` inside an arg (outside string literals) names a binding's
    /// storage. A binding without [mutable] emits `const`, so its `&` is
    /// `*const` — refuse only when the resolved parameter demands a mutable
    /// `*T`. Anything unresolvable (host vars, params, unmatched slots) cannot
    /// be proven wrong and passes.
    fn checkMutableBorrowArgs(self: *FlowChecker, inv: *const ast.Invocation, location: errors.SourceLocation, scope: *const std.ArrayList(BorrowScopeBind)) anyerror!void {
        const fields: []const ast.Field = if (self.findEventDecl(&inv.path)) |d| d.input.fields else &.{};
        for (inv.args, 0..) |arg, i| {
            const v = arg.value;
            var in_string = false;
            var j: usize = 0;
            while (j < v.len) : (j += 1) {
                const ch = v[j];
                if (in_string) {
                    if (ch == '\\') {
                        j += 1;
                    } else if (ch == '"') {
                        in_string = false;
                    }
                    continue;
                }
                if (ch == '"') {
                    in_string = true;
                    continue;
                }
                if (ch != '&' or j + 1 >= v.len or !ast.isKebabIdentChar(v[j + 1])) continue;
                var end = j + 1;
                while (end < v.len and ast.isKebabIdentChar(v[end])) end += 1;
                const name = v[j + 1 .. end];
                j = end - 1;
                if (name[0] == '_') continue;
                const bind = findBorrowScope(scope.items, name) orelse continue;
                if (bind.mutable) continue;
                const fi = ast.resolveArgFieldIndex(arg, i, fields) orelse continue;
                if (isMutablePointerType(fields[fi].type)) {
                    try self.reporter.addErrorWithHint(
                        .KORU107,
                        location.line,
                        location.column,
                        "'&{s}' borrows immutable binding '{s}' into mutable parameter '{s}' ({s})",
                        .{ name, name, fields[fi].name, fields[fi].type },
                        "annotate '{s}[mutable]' at the bind site to lend it mutably",
                        .{name},
                    );
                }
            }
        }
    }

    fn findBorrowScope(scope: []const BorrowScopeBind, name: []const u8) ?BorrowScopeBind {
        for (scope) |b| {
            if (std.mem.eql(u8, b.name, name)) return b;
        }
        return null;
    }

    // =========================================================================
    // KORU108 — a name the flow binds, referenced off its path.
    //
    // Arm bindings are arm-local and `: name` binds scope downstream only, so
    // a name can be bound SOMEWHERE in the flow and still be invisible where
    // it is spelled — the join after the arms (400_213), a sibling arm's body
    // (400_214), any disjoint branch. Before this check the reference sailed
    // through to emitted Zig and died on `use of undeclared identifier` — a
    // host sentence for a language fact.
    //
    // The walk uses checkShadowing's scope discipline verbatim: a bind is
    // live on the path from its site downward, and siblings restore the depth
    // between them — which is exactly what makes an arm binding invisible at
    // the join (the anonymous continuation the parser now nests beside the
    // arms). Only CORE argument text is scanned: args carrying captured
    // `source_value`/`expression_value` are library syntax (`stored {…}`
    // bodies, transform expression params), and string literals are skipped
    // whole, so `{{ }}` interpolation text is never read. Bound set and path
    // scope come from ONE site enumeration (collectArmSites/collectNodeSites)
    // so a bind kind it misses can neither enter the set nor flag — the arm
    // destructure `{ [row]s }` was the first divergence (400_215).
    // =========================================================================

    /// One name-introducing site, rendered for the diagnostic as
    /// `{glyph} {branch} {name}` (`| img t`, `! item x`, `| Profile p`) or
    /// `: {name}` for a call-site bind (glyph ':').
    const BindSite = struct { glyph: u8, branch: []const u8, name: []const u8 };

    /// Which member-access receivers the KORU182 check can enumerate a
    /// field set for. `decl` covers an impl flow's input params and
    /// `| branch` payload bindings; `kernel_shape` covers `| computed` /
    /// `| kernel` branch bindings inside a `kernel:init(T)` /
    /// `kernel:pairwise(T)` flow (both carry T receivers). Receivers
    /// outside these keep the host's `no member` check — conservative.
    const MemberCtx = struct {
        decl: ?*const ast.EventDecl = null,
        kernel_shape: ?[]const u8 = null,
    };

    /// A member access receiver extracted from expression text: `p.` gives
    /// root `p`; `a.b[i].` gives root `a` with path `[b]` (indexers peel to
    /// the element type later, in fieldsOfTypeText). `start` is the byte
    /// offset where the receiver text begins, for the diagnostic message.
    const MemberReceiver = struct {
        root: []const u8,
        start: usize,
    };

    /// Walk left from the '.' at `dot_pos` to find the receiver's root
    /// name and intermediate member segments (pushed right-to-left into
    /// `member_path` — callers iterate it backwards). Indexers `expr[i]`
    /// peel past the brackets. Receivers that are not name-shaped —
    /// calls `f().x-c`, parens, literals, `..` ranges — return null.
    fn memberReceiver(allocator: std.mem.Allocator, v: []const u8, dot_pos: usize, member_path: *std.ArrayList([]const u8)) !?MemberReceiver {
        var j = dot_pos;
        while (j > 0) {
            var e = j;
            while (e > 0 and v[e - 1] == ']') {
                e -= 1;
                var depth: usize = 1;
                while (e > 0) {
                    e -= 1;
                    if (v[e] == ']') depth += 1;
                    if (v[e] == '[') {
                        depth -= 1;
                        if (depth == 0) break;
                    }
                }
                if (depth != 0) return null;
            }
            var s = e;
            while (s > 0 and ast.isKebabIdentChar(v[s - 1])) s -= 1;
            if (s == e) return null;
            const ident = v[s..e];
            if (s > 0 and v[s - 1] == '.') {
                if (s >= 2 and v[s - 2] == '.') return null;
                try member_path.append(allocator, ident);
                j = s - 1;
                continue;
            }
            return .{ .root = ident, .start = s };
        }
        return null;
    }

    /// `member_path` arrives right-to-left; this walks it reversed so
    /// `a.b[i].x-c` descends root `a` → field `b` → its element fields.
    fn memberFieldNames(self: *FlowChecker, root: []const u8, member_path: []const []const u8, ctx: *const MemberCtx, bound: *const std.StringHashMap(BindSite)) anyerror!?std.ArrayList(ast.Field) {
        var fields: ?std.ArrayList(ast.Field) = null;
        if (ctx.decl) |decl| {
            for (decl.input.fields) |f| {
                if (std.mem.eql(u8, f.name, root)) {
                    fields = try self.fieldsOfTypeText(f.type);
                    break;
                }
            }
        }
        if (fields == null) {
            if (bound.get(root)) |site| {
                if (ctx.kernel_shape) |shape_name| {
                    // `| computed c` binds the kernel's element slice and
                    // `| kernel k` the element — both carry T's field set.
                    if (std.mem.eql(u8, site.branch, "computed") or std.mem.eql(u8, site.branch, "kernel"))
                        fields = try self.fieldsOfTypeText(shape_name);
                }
                if (fields == null) {
                    if (ctx.decl) |decl| {
                        for (decl.branches) |*b| {
                            if (std.mem.eql(u8, b.name, site.branch)) {
                                fields = if (b.payload.fields.len == 1)
                                    try self.fieldsOfTypeText(b.payload.fields[0].type)
                                else if (b.payload.fields.len > 1)
                                    try self.dupFieldList(b.payload.fields)
                                else
                                    null;
                                break;
                            }
                        }
                    }
                }
            }
        }
        var cur = fields orelse return null;
        var i = member_path.len;
        while (i > 0) {
            i -= 1;
            const seg = member_path[i];
            var next: ?ast.Field = null;
            for (cur.items) |f| {
                if (std.mem.eql(u8, f.name, seg)) {
                    next = f;
                    break;
                }
            }
            const f = next orelse {
                cur.deinit(self.allocator);
                return null;
            };
            const next_fields = (try self.fieldsOfTypeText(f.type)) orelse {
                cur.deinit(self.allocator);
                return null;
            };
            cur.deinit(self.allocator);
            cur = next_fields;
        }
        return cur;
    }

    /// Type text → field set, when the text statically names a record.
    /// Peels `? * [] [N] const` to the payload — `[]Body` receivers answer
    /// with Body's fields, which is what `c[i].x-c` needs. Inline
    /// `{ a: T, b: U }` parses directly; a bare name resolves through
    /// host_type_decl / kernel:shape declarations. Anything else —
    /// scalars, generics, host types — declines and keeps the host check.
    fn fieldsOfTypeText(self: *FlowChecker, ty_in: []const u8) anyerror!?std.ArrayList(ast.Field) {
        var t = std.mem.trim(u8, ty_in, " \t");
        while (t.len > 0) {
            if (t[0] == '?' or t[0] == '*') {
                t = std.mem.trim(u8, t[1..], " \t");
                continue;
            }
            if (t[0] == '[') {
                const close = std.mem.indexOfScalar(u8, t, ']') orelse break;
                t = std.mem.trim(u8, t[close + 1 ..], " \t");
                continue;
            }
            if (std.mem.startsWith(u8, t, "const ")) {
                t = std.mem.trim(u8, t[6..], " \t");
                continue;
            }
            break;
        }
        if (t.len == 0) return null;
        if (t[0] == '{') return self.recordFieldHeads(t);
        for (t) |ch| {
            if (!ast.isKebabIdentChar(ch)) return null;
        }
        return self.namedTypeFields(t);
    }

    /// `{ x: i64, y: i64 }` and bare `x: i64, y: i64,` (kernel:shape
    /// source arg) → the field heads. Commas nested inside a field's type
    /// (`f: { a: i64, b: i64 }`) are depth-tracked; quoted text is skipped.
    fn recordFieldHeads(self: *FlowChecker, text_in: []const u8) anyerror!?std.ArrayList(ast.Field) {
        var t = std.mem.trim(u8, text_in, " \t\n");
        if (t.len >= 2 and t[0] == '{' and t[t.len - 1] == '}') {
            t = std.mem.trim(u8, t[1 .. t.len - 1], " \t\n");
        }
        var out: std.ArrayList(ast.Field) = .empty;
        errdefer out.deinit(self.allocator);
        var depth: usize = 0;
        var in_string = false;
        var start: usize = 0;
        var i: usize = 0;
        while (i <= t.len) : (i += 1) {
            if (i == t.len or (t[i] == ',' and depth == 0 and !in_string)) {
                const part = std.mem.trim(u8, t[start..i], " \t\n");
                if (part.len > 0) {
                    if (std.mem.indexOfScalar(u8, part, ':')) |colon| {
                        const fname = std.mem.trim(u8, part[0..colon], " \t\n");
                        const ftype = std.mem.trim(u8, part[colon + 1 ..], " \t\n");
                        if (fname.len > 0) try out.append(self.allocator, .{ .name = fname, .type = ftype });
                    }
                }
                start = i + 1;
            } else if (t[i] == '"' or t[i] == '\'') {
                in_string = !in_string;
            } else if (!in_string) {
                if (t[i] == '{' or t[i] == '(' or t[i] == '[') depth += 1;
                if (t[i] == '}' or t[i] == ')' or t[i] == ']') {
                    if (depth == 0) return null;
                    depth -= 1;
                }
            }
        }
        return out;
    }

    fn dupFieldList(self: *FlowChecker, fields: []const ast.Field) anyerror!std.ArrayList(ast.Field) {
        var out: std.ArrayList(ast.Field) = .empty;
        for (fields) |f| try out.append(self.allocator, f);
        return out;
    }

    /// Named record lookup across two declaration families: `.kz`
    /// `host_type_decl` (`pub const Body = struct …`) and the kernel DSL's
    /// `std/kernel:shape(T)` flows, whose field heads live in the `source`
    /// arg text. Mirrors findEventDecl's search shape (top items plus
    /// module_decl items, recursed).
    fn namedTypeFields(self: *FlowChecker, type_name: []const u8) anyerror!?std.ArrayList(ast.Field) {
        const items = self.ast_items orelse return null;
        return self.namedTypeFieldsIn(items, type_name);
    }

    fn namedTypeFieldsIn(self: *FlowChecker, items: []const ast.Item, type_name: []const u8) anyerror!?std.ArrayList(ast.Field) {
        for (items) |*item| {
            switch (item.*) {
                .host_type_decl => |*htd| {
                    if (std.mem.eql(u8, htd.name, type_name))
                        return try self.dupFieldList(htd.shape.fields);
                },
                .flow => |*fl| {
                    if (kernelShapeSourceText(fl)) |pair| {
                        if (std.mem.eql(u8, pair.name, type_name))
                            return try self.recordFieldHeads(pair.source);
                    }
                },
                .module_decl => |*m| {
                    if (try self.namedTypeFieldsIn(m.items, type_name)) |f| return f;
                },
                else => {},
            }
        }
        return null;
    }

    /// `std/kernel:shape(T)` head → { T-name, source field text }.
    fn kernelShapeSourceText(fl: *const ast.Flow) ?struct { name: []const u8, source: []const u8 } {
        const node = fl.body.node orelse return null;
        const inv = switch (node) {
            .invocation => |*i| i,
            else => return null,
        };
        const mq = inv.path.module_qualifier orelse return null;
        if (!std.mem.eql(u8, mq, "std.kernel")) return null;
        if (inv.path.segments.len != 1 or !std.mem.eql(u8, inv.path.segments[0], "shape")) return null;
        var shape_name: ?[]const u8 = null;
        var source: ?[]const u8 = null;
        for (inv.args) |arg| {
            if (std.mem.eql(u8, arg.name, "expr"))
                shape_name = std.mem.trim(u8, arg.value, "\" ");
            if (std.mem.eql(u8, arg.name, "source"))
                source = arg.value;
        }
        const n = shape_name orelse return null;
        const s = source orelse return null;
        return .{ .name = n, .source = s };
    }

    /// THE name-introducing fields on a continuation — arm-position binds,
    /// live when the continuation's own node runs: `| img t` binds `t`, and
    /// the arm-level destructure `! query { [row]s, [ordinal]o }` binds each
    /// leaf. Single enumeration shared by the bound-set collection and the
    /// path-scope walk so the two can never diverge on what counts as a bind.
    fn collectArmSites(self: *FlowChecker, cont: *const ast.Continuation, out: *std.ArrayList(BindSite)) anyerror!void {
        const glyph: u8 = if (cont.kind == .terminal) '|' else '!';
        if (cont.binding) |b| {
            if (b.len > 0 and b[0] != '_') try out.append(self.allocator, .{ .glyph = glyph, .branch = cont.branch, .name = b });
        }
        for (cont.destructure) |f| {
            try self.appendDestructureSites(out, f, glyph, cont.branch);
        }
    }

    /// Node-position binds, live downstream of the node: `: name` and
    /// `: {destructure}` on invocation-shaped nodes, `binding` on a
    /// metatype_binding node. Tap/template-produced sites are gated out the
    /// same way KORU106's walk gates them.
    fn collectNodeSites(self: *FlowChecker, node: ast.Node, out: *std.ArrayList(BindSite)) anyerror!void {
        switch (node) {
            .invocation => |*inv| try self.collectCallSites(inv, out),
            .label_with_invocation => |*lwi| try self.collectCallSites(&lwi.invocation, out),
            .metatype_binding => |*mb| {
                if (!mb.inserted_by_tap and !mb.from_opaque_tap and
                    mb.binding.len > 0 and mb.binding[0] != '_')
                {
                    try out.append(self.allocator, .{ .glyph = '|', .branch = mb.metatype, .name = mb.binding });
                }
            },
            else => {},
        }
    }

    fn collectCallSites(self: *FlowChecker, inv: *const ast.Invocation, out: *std.ArrayList(BindSite)) anyerror!void {
        if (inv.inserted_by_tap or inv.from_opaque_tap or
            self.invocationResolvesToTemplateProc(&inv.path)) return;
        if (inv.return_binding) |rb| {
            if (rb.len > 0 and rb[0] != '_') try out.append(self.allocator, .{ .glyph = ':', .branch = "", .name = rb });
        }
        for (inv.return_destructure) |f| {
            try self.appendDestructureSites(out, f, ':', "");
        }
    }

    fn appendDestructureSites(self: *FlowChecker, out: *std.ArrayList(BindSite), f: ast.DestructureField, glyph: u8, branch: []const u8) anyerror!void {
        if (f.name.len > 0 and f.name[0] != '_') try out.append(self.allocator, .{ .glyph = glyph, .branch = branch, .name = f.name });
    }

    /// Every bind site anywhere in the flow, first spelling wins — the set a
    /// reference must be in before scope is even consulted.
    fn collectFlowBinds(self: *FlowChecker, cont: *const ast.Continuation, bound: *std.StringHashMap(BindSite)) anyerror!void {
        if (cont.is_transformed_subtree) return;

        var sites: std.ArrayList(BindSite) = .empty;
        defer sites.deinit(self.allocator);
        try self.collectArmSites(cont, &sites);
        for (sites.items) |site| {
            if (!bound.contains(site.name)) try bound.put(site.name, site);
        }

        if (cont.node) |node| {
            sites.clearRetainingCapacity();
            try self.collectNodeSites(node, &sites);
            for (sites.items) |site| {
                if (!bound.contains(site.name)) try bound.put(site.name, site);
            }
        }

        for (cont.continuations) |*child| {
            try self.collectFlowBinds(child, bound);
        }
    }

    /// Path-scoped walk over `inv.args` values. Arm binds are live when the
    /// continuation's own node runs (pushed before the arg scan); node binds
    /// scope downstream only (pushed after it) — the same ordering
    /// checkMutableBorrows documents.
    fn checkUnboundReferences(self: *FlowChecker, cont: *const ast.Continuation, scope: *std.ArrayList([]const u8), bound: *const std.StringHashMap(BindSite), member_ctx: *const MemberCtx) anyerror!void {
        if (cont.is_transformed_subtree) return;

        const depth = scope.items.len;
        defer scope.shrinkRetainingCapacity(depth);

        var sites: std.ArrayList(BindSite) = .empty;
        defer sites.deinit(self.allocator);
        try self.collectArmSites(cont, &sites);
        for (sites.items) |site| try scope.append(self.allocator, site.name);

        if (cont.node) |node| {
            switch (node) {
                .invocation => |*inv| try self.checkUnboundReferenceArgs(inv, inv.args, cont.location, scope.items, bound, member_ctx),
                .label_with_invocation => |*lwi| try self.checkUnboundReferenceArgs(&lwi.invocation, lwi.invocation.args, cont.location, scope.items, bound, member_ctx),
                .label_jump => |*lj| try self.checkUnboundReferenceArgs(null, lj.args, cont.location, scope.items, bound, member_ctx),
                else => {},
            }
            if (cont.condition) |cond| try self.checkNameTokenScan(cond, cont.location, scope.items, bound, member_ctx);
            switch (node) {
                .expression => |expr| try self.checkNameTokenScan(expr, cont.location, scope.items, bound, member_ctx),
                .branch_constructor => |*bc| {
                    if (bc.plain_value) |pv| try self.checkNameTokenScan(pv, cont.location, scope.items, bound, member_ctx);
                    for (bc.fields) |field| {
                        if (field.expression_str) |expr| try self.checkNameTokenScan(expr, cont.location, scope.items, bound, member_ctx);
                    }
                },
                .assignment => |*asgn| {
                    for (asgn.fields) |field| {
                        if (field.expression_str) |expr| try self.checkNameTokenScan(expr, cont.location, scope.items, bound, member_ctx);
                    }
                },
                .conditional => |*cond| try self.checkNameTokenScan(cond.condition, cont.location, scope.items, bound, member_ctx),
                .switch_result => |*sw| try self.checkNameTokenScan(sw.expression, cont.location, scope.items, bound, member_ctx),
                .foreach => |*fe| try self.checkNameTokenScan(fe.iterable, cont.location, scope.items, bound, member_ctx),
                .conditional_block => |*cb| {
                    if (cb.condition) |c| try self.checkNameTokenScan(c, cont.location, scope.items, bound, member_ctx);
                },
                else => {},
            }
            sites.clearRetainingCapacity();
            try self.collectNodeSites(node, &sites);
            for (sites.items) |site| try scope.append(self.allocator, site.name);
        }

        // NamedBranch bodies hang inside the NODE, not cont.continuations —
        // without this descent `if(x) | then -> q-b` arm bodies go unscanned
        // and the kebab trap slips through verbatim (validateBindingUsage
        // walks the same branches for the same reason).
        if (cont.node) |node| {
            const branch_bodies: []const ast.NamedBranch = switch (node) {
                .foreach => |*fe| fe.branches,
                .conditional => |*cd| cd.branches,
                .switch_result => |*sw| sw.branches,
                else => &.{},
            };
            for (branch_bodies) |*branch| {
                const branch_depth = scope.items.len;
                if (branch.binding) |b| try scope.append(self.allocator, b);
                for (branch.body) |*body_cont| {
                    try self.checkUnboundReferences(body_cont, scope, bound, member_ctx);
                }
                scope.shrinkRetainingCapacity(branch_depth);
            }
        }

        for (cont.continuations) |*child| {
            try self.checkUnboundReferences(child, scope, bound, member_ctx);
        }
    }

    /// Identifiers in a plain arg's expression text: string literals are
    /// skipped whole, `.`-led member names and `@`-led builtins are not
    /// references, and `args` carrying captured source/expression bodies are
    /// library syntax this pass does not open. A [transform] invocation's own
    /// args are data the rewrite consumes, not references; synthesized
    /// invocations (taps, template-proc splices) carry temporaries, not
    /// author text. `inv` is null for label-jump args, which carry no such
    /// marks. First offender per invocation only.
    fn checkUnboundReferenceArgs(self: *FlowChecker, inv: ?*const ast.Invocation, args: []const ast.Arg, location: errors.SourceLocation, scope: []const []const u8, bound: *const std.StringHashMap(BindSite), member_ctx: *const MemberCtx) anyerror!void {
        if (inv) |i| {
            if (i.inserted_by_tap or i.from_opaque_tap or
                self.invocationResolvesToTemplateProc(&i.path) or
                self.invocationIsTransform(&i.path)) return;
        }
        for (args) |arg| {
            if (arg.source_value != null or arg.expression_value != null) continue;
            try self.checkNameTokenScan(arg.value, location, scope, bound, member_ctx);
        }
    }

    /// Scan one expression text for references: string literals are skipped
    /// whole, `.`-led member names and `@`-led builtins are not references.
    /// KORU108 fires on a name bound SOMEWHERE in the flow but not in scope
    /// here; KORU181 fires on an unspaced `-` that joined two bound names
    /// into one undeclared kebab identifier; KORU182 fires the same trap in
    /// member position (`p.x-c` reads as the field name `x-c`) when the
    /// receiver's field set is statically enumerable.
    fn checkNameTokenScan(self: *FlowChecker, v: []const u8, location: errors.SourceLocation, scope: []const []const u8, bound: *const std.StringHashMap(BindSite), member_ctx: *const MemberCtx) anyerror!void {
        var in_string = false;
        var quote: u8 = 0;
        var i: usize = 0;
        while (i < v.len) {
            const ch = v[i];
            if (in_string) {
                if (ch == '\\') {
                    i += 1;
                } else if (ch == quote) {
                    in_string = false;
                }
                i += 1;
                continue;
            }
            if (ch == '"' or ch == '\'') {
                in_string = true;
                quote = ch;
                i += 1;
                continue;
            }
            const is_start = (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or ch == '_';
            if (!is_start) {
                i += 1;
                continue;
            }
            var end = i + 1;
            while (end < v.len and ast.isKebabIdentChar(v[end])) end += 1;
            const name = v[i..end];
            const member_dot = ast.precededByMemberDot(v, i);
            const is_ref = name[0] != '_' and !(i > 0 and v[i - 1] == '@') and !member_dot;
            if (member_dot and std.mem.indexOfScalar(u8, name, '-') != null) {
                try self.checkMemberKebab(v, i, name, location, scope, bound, member_ctx);
            }
            if (is_ref) {
                // `{ a-b: v }` field-name positions (and `a-b:` named args)
                // are declarations, not references — a name followed by ':'
                // never reads a binding, for KORU108 and KORU181 alike.
                var k = end;
                while (k < v.len and (v[k] == ' ' or v[k] == '\t')) k += 1;
                const name_position = k < v.len and v[k] == ':';
                if (bound.get(name)) |site| {
                    var in_scope = false;
                    for (scope) |s| {
                        if (std.mem.eql(u8, s, name)) {
                            in_scope = true;
                            break;
                        }
                    }
                    if (!in_scope and !name_position) {
                        const bindtext = if (site.glyph == ':')
                            try std.fmt.allocPrint(self.allocator, ": {s}", .{site.name})
                        else
                            try std.fmt.allocPrint(self.allocator, "{c} {s} {s}", .{ site.glyph, site.branch, site.name });
                        defer self.allocator.free(bindtext);
                        try self.off_path_refs.put(name, {});
                        try self.reporter.addErrorWithHint(
                            .KORU108,
                            location.line,
                            location.column,
                            "'{s}' is not in scope here — it is bound by '{s}', and an arm's bindings end with that arm",
                            .{ name, bindtext },
                            "move this step into the arm body",
                            .{},
                        );
                        return;
                    }
                } else if (std.mem.indexOfScalar(u8, name, '-') != null) {
                    // `-` is a name glyph, so `a-b` is one identifier, not
                    // subtraction. When the whole name binds nothing but
                    // every `-`-segment resolves, the author almost surely
                    // meant `a - b`.
                    var in_scope = false;
                    for (scope) |s| {
                        if (std.mem.eql(u8, s, name)) {
                            in_scope = true;
                            break;
                        }
                    }
                    if (!name_position and !in_scope) {
                        var all_resolved = true;
                        var segs = std.mem.splitScalar(u8, name, '-');
                        while (segs.next()) |seg| {
                            if (seg.len == 0) {
                                all_resolved = false;
                                break;
                            }
                            if (!bound.contains(seg)) {
                                var seg_in_scope = false;
                                for (scope) |s| {
                                    if (std.mem.eql(u8, s, seg)) {
                                        seg_in_scope = true;
                                        break;
                                    }
                                }
                                if (!seg_in_scope) {
                                    all_resolved = false;
                                    break;
                                }
                            }
                        }
                        if (all_resolved) {
                            const spaced = try std.mem.join(self.allocator, " - ", blk: {
                                var parts: std.ArrayList([]const u8) = .empty;
                                var segs2 = std.mem.splitScalar(u8, name, '-');
                                while (segs2.next()) |seg| try parts.append(self.allocator, seg);
                                break :blk parts.items;
                            });
                            defer self.allocator.free(spaced);
                            try self.reporter.addErrorWithHint(
                                .KORU181,
                                location.line,
                                location.column,
                                "'{s}' reads as one name, not subtraction — `-` joins identifiers (kebab), and no '{s}' is declared",
                                .{ name, name },
                                "write '{s}' for subtraction",
                                .{spaced},
                            );
                            return;
                        }
                    }
                }
            }
            i = end;
        }
    }

    /// KORU182 — the `-` trap in member position. `p.x-c` resolves as the
    /// field NAME `x-c` under the same uniform ruling as name position:
    /// member tokens were never subtraction either. When the receiver's
    /// record fields are statically enumerable (impl input params, branch
    /// payload bindings, kernel `| computed`/`| kernel` bindings) and the
    /// set holds `x` while `c` resolves as a name — but `x-c` itself is no
    /// field — the author almost surely wrote `p.x - c` unspaced, and the
    /// emitted `x_3`-shaped member lookup dies in the host as
    /// `no field named`. First `x-c` is diagnosed, never guessed at: a
    /// declared kebab field name stays a legal member spelling.
    fn checkMemberKebab(self: *FlowChecker, v: []const u8, name_start: usize, name: []const u8, location: errors.SourceLocation, scope: []const []const u8, bound: *const std.StringHashMap(BindSite), member_ctx: *const MemberCtx) anyerror!void {
        var member_path: std.ArrayList([]const u8) = .empty;
        defer member_path.deinit(self.allocator);
        const recv = (try memberReceiver(self.allocator, v, name_start - 1, &member_path)) orelse return;
        var fields = (try self.memberFieldNames(recv.root, member_path.items, member_ctx, bound)) orelse return;
        defer fields.deinit(self.allocator);

        for (fields.items) |f| {
            if (std.mem.eql(u8, f.name, name)) return;
        }

        var segs = std.mem.splitScalar(u8, name, '-');
        const first = segs.next() orelse return;
        if (first.len == 0) return;
        var first_is_field = false;
        for (fields.items) |f| {
            if (std.mem.eql(u8, f.name, first)) {
                first_is_field = true;
                break;
            }
        }
        if (!first_is_field) return;
        var rest: std.ArrayList([]const u8) = .empty;
        defer rest.deinit(self.allocator);
        while (segs.next()) |seg| {
            if (seg.len == 0) return;
            var resolves = bound.contains(seg);
            if (!resolves) {
                for (scope) |s| {
                    if (std.mem.eql(u8, s, seg)) {
                        resolves = true;
                        break;
                    }
                }
            }
            if (!resolves) return;
            try rest.append(self.allocator, seg);
        }
        const rest_joined = try std.mem.join(self.allocator, " - ", rest.items);
        defer self.allocator.free(rest_joined);
        const recv_text = v[recv.start .. name_start - 1];
        try self.reporter.addErrorWithHint(
            .KORU182,
            location.line,
            location.column,
            "'{s}.{s}' reads as the field name '{s}', not subtraction — `-` joins identifiers (kebab), and '{s}' has no field '{s}'",
            .{ recv_text, name, name, recv_text, name },
            "for subtraction write the segments spaced: '{s} - {s}'",
            .{ first, rest_joined },
        );
    }

    /// True when the invocation's event is declared `[transform]` — its arg
    /// text is the rewrite's input data, not a reference for the scope walk.
    fn invocationIsTransform(self: *FlowChecker, path: *const ast.DottedPath) bool {
        if (self.findEventDecl(path)) |event_decl| {
            return annotation_parser.hasPart(event_decl.annotations, "transform");
        }
        return false;
    }

    fn isMutablePointerType(ty: []const u8) bool {
        const t = std.mem.trim(u8, ty, " \t");
        if (std.mem.startsWith(u8, t, "*")) return !std.mem.startsWith(u8, t, "*const");
        if (std.mem.startsWith(u8, t, "[*")) return !(std.mem.startsWith(u8, t, "[*]const") or std.mem.startsWith(u8, t, "[*] const"));
        return false;
    }

    fn isBindingUsed(self: *FlowChecker, cont: *const ast.Continuation, binding: []const u8) bool {
        return self.continuationUsesBindingRecursive(cont, binding);
    }

    fn continuationUsesBindingRecursive(self: *FlowChecker, cont: *const ast.Continuation, binding: []const u8) bool {
        // Check condition
        if (cont.condition) |cond| {
            if (containsIdentifier(cond, binding)) return true;
        }

        // Check node
        if (cont.node) |node| {
            if (self.nodeUsesBinding(node, binding)) return true;
        }

        // Check nested continuations
        for (cont.continuations) |*nested| {
            if (self.continuationUsesBindingRecursive(nested, binding)) return true;
        }

        return false;
    }

    fn nodeUsesBinding(self: *FlowChecker, node: ast.Node, binding: []const u8) bool {
        switch (node) {
            .invocation => |inv| {
                for (inv.args) |arg| {
                    if (containsIdentifier(arg.value, binding)) return true;
                }
                // Transform-grafted generated code on the invocation
                // (Invocation.inline_body) — scan it like inline code.
                if (inv.inline_body) |ib| {
                    if (containsIdentifier(ib, binding)) return true;
                }
            },
            .branch_constructor => |bc| {
                // Check plain_value for shorthand syntax like `e { result.e }`
                if (bc.plain_value) |pv| {
                    if (containsIdentifier(pv, binding)) return true;
                }
                for (bc.fields) |field| {
                    const value = if (field.expression_str) |expr| expr else field.type;
                    if (containsIdentifier(value, binding)) return true;
                }
                // The parser produces a BranchConstructor for `IDENT [EXPR]`
                // shapes at body position (backward compat with subflow
                // rebroadcasts). When branch_name matches the binding, the
                // identifier is ALSO a valid Zig binding-ref reading
                // (effect-branch resume context). Count as use either way.
                if (bc.fields.len == 0 and std.mem.eql(u8, bc.branch_name, binding)) {
                    return true;
                }
            },
            .label_with_invocation => |lwi| {
                for (lwi.invocation.args) |arg| {
                    if (containsIdentifier(arg.value, binding)) return true;
                }
            },
            .label_jump => |lj| {
                for (lj.args) |arg| {
                    if (containsIdentifier(arg.value, binding)) return true;
                }
            },
            .inline_code => |ic| {
                if (containsIdentifier(ic, binding)) return true;
            },
            .expression => |expr| {
                if (containsIdentifier(expr, binding)) return true;
            },
            .foreach => |fe| {
                if (containsIdentifier(fe.iterable, binding)) return true;
                for (fe.branches) |*branch| {
                    for (branch.body) |*body_cont| {
                        if (self.continuationUsesBindingRecursive(body_cont, binding)) return true;
                    }
                }
            },
            .conditional => |cond| {
                if (containsIdentifier(cond.condition, binding)) return true;
                for (cond.branches) |*branch| {
                    for (branch.body) |*body_cont| {
                        if (self.continuationUsesBindingRecursive(body_cont, binding)) return true;
                    }
                }
            },
            .assignment => |asgn| {
                if (std.mem.eql(u8, asgn.target, binding)) return true;
                for (asgn.fields) |field| {
                    const value = if (field.expression_str) |expr| expr else field.type;
                    if (containsIdentifier(value, binding)) return true;
                }
            },
            else => {},
        }
        return false;
    }

    /// RULING 3 — a no-op `_` body on an effect branch is illegal when the
    /// branch is ALSO handled by a sibling continuation (KORU039).
    /// `! row r when g |> work` already covers the fires it matches; an
    /// unmatched fire is a no-op by nature — effects are per-fire filters, not
    /// terminal routing. The discard sibling handles nothing and borrows
    /// `|`-branch exhaustiveness intuition where none applies. `|` outcome
    /// discards stay legal (a result must land somewhere — and KORU050 may
    /// require the unguarded arm); a LONE `! row _ |> _` on a required effect
    /// also stays legal (explicit handle-and-ignore — RULING 1's carve-out).
    /// Runs in both modes and recurses the continuation tree: the shape is
    /// decidable without decls (kind + terminal body are parse-level), so
    /// `--check` catches it at the frontend boundary.
    fn checkEffectDiscardSibling(self: *FlowChecker, continuations: []const ast.Continuation) !bool {
        // Group effect branches by name — a discard is only noise when the
        // branch has a real sibling handler.
        var group_sizes = std.StringHashMap(usize).init(self.allocator);
        defer group_sizes.deinit();
        for (continuations) |*cont| {
            if (cont.kind != .effect) continue;
            const gop = try group_sizes.getOrPut(cont.branch);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
        var found = false;
        for (continuations) |*cont| {
            if (cont.kind != .effect) continue;
            const node = cont.node orelse continue;
            if (node != .terminal) continue; // body must be a bare `_` no-op
            if ((group_sizes.get(cont.branch) orelse 0) < 2) continue;
            try self.reporter.addErrorAtLocationWithHint(
                .KORU039,
                cont.location,
                "no-op `_` body on effect branch '{s}' — the branch is already handled by a sibling; an effect is a per-fire filter, so an unmatched fire needs no discard",
                .{cont.branch},
                "omit the discard — `! {s}` handlers cover the fires they match; the rest are no-ops already. `|` outcome discards stay legal — a result must route somewhere.",
                .{cont.branch},
            );
            found = true;
        }
        // Recurse into branch sets hanging off each continuation's node —
        // a nested invocation's branches are the same shape one level down.
        // Transform nodes' branches are transform DATA, not handlers.
        for (continuations) |*cont| {
            if (cont.is_transformed_subtree) continue;
            const node_is_transform = blk: {
                const node = cont.node orelse break :blk false;
                if (node != .invocation) break :blk false;
                const d = self.findEventDecl(&node.invocation.path) orelse break :blk false;
                break :blk annotation_parser.hasPart(d.annotations, "transform");
            };
            if (node_is_transform) continue;
            if (try self.checkEffectDiscardSibling(cont.continuations)) found = true;
        }
        return found;
    }

    fn validateContinuationWhenClauses(self: *FlowChecker, cont: *const ast.Continuation, location: errors.SourceLocation) !void {
        // A transformed subtree (capture's grafted `''` void-chain) carries the
        // transform exemption — its synthesized `''` children are sequential
        // void-chain steps, not when-guarded branches, so KORU050/051 do not
        // apply. Mirrors the flow-level `is_transformed` skip.
        if (cont.is_transformed_subtree) return;
        // Validate when-clauses in nested continuations
        if (cont.continuations.len > 0) {
            // These continuations handle the event invoked by `cont.node`; look
            // up its declared branches so RULING 2 (optional effect → no else
            // required) applies at nested depth too.
            const nested_branches: []const ast.Branch = blk: {
                const node = cont.node orelse break :blk &.{};
                if (node != .invocation) break :blk &.{};
                const d = self.findEventDecl(&node.invocation.path) orelse break :blk &.{};
                break :blk d.branches;
            };
            // The group hangs off THIS step — a group-level verdict points at
            // the step, never the flow head the caller's location may name.
            const group_loc = if (cont.location.line != 0) cont.location else location;
            try self.validateWhenClauseExhaustiveness(cont.continuations, group_loc, nested_branches);

            // Recursively validate deeper nesting
            for (cont.continuations) |*nested| {
                try self.validateContinuationWhenClauses(
                    nested,
                    if (nested.location.line != 0) nested.location else group_loc,
                );
            }
        }
    }

    /// RULING 1 — a no-op `_` body on an OPTIONAL branch is illegal, on `! ?`
    /// effect branches (KORU037) and `| ?` terminal branches (KORU054) alike.
    /// Returns true (and reports) when the flow contains one, so the caller
    /// short-circuits the rest of this flow's judgments. Arming an optional
    /// branch only to do nothing is pure noise — omitting the arm already
    /// discards it — AND a hazard: if the branch is later promoted to
    /// REQUIRED, a no-op arm would silently swallow the event instead of
    /// surfacing the must-handle error. A no-op `_` on a REQUIRED branch
    /// stays legal (handle-and-ignore carries meaning), and `| b _ |>
    /// <action>` stays legal (discard the payload but actually act — the body
    /// is not `_`). Recurses the continuation tree: a nested invocation's
    /// arms are checked against that invocation's own declared branches.
    fn checkOptionalNoopDiscard(self: *FlowChecker, continuations: []const ast.Continuation, decl_branches: []const ast.Branch) !bool {
        var found = false;
        for (continuations) |*cont| {
            // Compiler-synthesized arms (discharge padding, transform grafts)
            // are legal machinery, not consumer spelling — the flag exempts
            // them from a rule that judges user-authored text.
            if (cont.is_transformed_subtree) continue;
            const node = cont.node orelse continue;
            if (node != .terminal) continue; // body must be a bare `_` no-op
            for (decl_branches) |b| {
                if (!std.mem.eql(u8, b.name, cont.branch)) continue;
                if (b.kind != cont.kind or !b.is_optional) continue;
                if (b.kind == .effect) {
                    try self.reporter.addErrorAtLocationWithHint(
                        .KORU037,
                        cont.location,
                        "no-op `_` body on optional effect branch '{s}' — subscribing to an optional effect only to do nothing is pure noise",
                        .{cont.branch},
                        "omit the handler entirely. A no-op is also a hazard: if '{s}' is later promoted to REQUIRED, this handler would silently swallow the event instead of surfacing the must-handle error. To act, replace `_` with a real step; to intentionally handle-and-ignore, the branch must be REQUIRED (drop the `?`), not optional.",
                        .{cont.branch},
                    );
                } else {
                    try self.reporter.addErrorAtLocationWithHint(
                        .KORU054,
                        cont.location,
                        "no-op `_` body on optional terminal branch '{s}' — arming an optional outcome only to discard it is pure noise",
                        .{cont.branch},
                        "omit the arm entirely — an unarmed optional branch already discards the outcome. A no-op is also a hazard: if '{s}' is later promoted to REQUIRED, this arm would silently swallow it instead of surfacing the must-handle error. To act, replace `_` with a real step; to intentionally handle-and-ignore, the branch must be REQUIRED (drop the `?`), not optional.",
                        .{cont.branch},
                    );
                }
                found = true;
                // One diagnostic per arm — a module-wide vocabulary can carry
                // the same branch name on two sibling decls.
                break;
            }
        }
        // Recurse one level down everywhere: children of an invocation cont
        // arm that invocation (check them against its declared branches);
        // children of anything else (`| then` bodies, transform arms like
        // `| captured`, mid-chain steps) carry no checkable arms themselves —
        // an empty branch set — but may hold invocations worth descending.
        for (continuations) |*cont| {
            if (cont.is_transformed_subtree) continue;
            if (cont.continuations.len == 0) continue;
            const child_branches: []const ast.Branch = blk: {
                const node = cont.node orelse break :blk &.{};
                if (node != .invocation) break :blk &.{};
                const d = self.findEventDecl(&node.invocation.path) orelse break :blk &.{};
                // A transform invocation's arms are judged against its whole
                // module's vocabulary — it forwards them to sibling decls.
                if (annotation_parser.hasPart(d.annotations, "transform"))
                    break :blk try self.moduleArmVocabulary(d);
                break :blk d.branches;
            };
            if (try self.checkOptionalNoopDiscard(cont.continuations, child_branches)) found = true;
        }
        // Reporter carries the failure; checkSourceFile fails via hasErrors →
        // FlowValidationFailed. Return whether to short-circuit this flow.
        return found;
    }

    fn validateWhenClauseExhaustiveness(self: *FlowChecker, continuations: []const ast.Continuation, location: errors.SourceLocation, declared: []const ast.Branch) !void {
        if (continuations.len == 0) return;

        // Group continuations by branch name
        var branch_groups = std.StringHashMap(std.ArrayList(*const ast.Continuation)).init(self.allocator);
        defer {
            var it = branch_groups.iterator();
            while (it.next()) |entry| {
                entry.value_ptr.deinit(self.allocator);
            }
            branch_groups.deinit();
        }

        for (continuations) |*cont| {
            const entry = try branch_groups.getOrPut(cont.branch);
            if (!entry.found_existing) {
                entry.value_ptr.* = std.ArrayList(*const ast.Continuation){ .items = &.{}, .capacity = 0 };
            }
            try entry.value_ptr.append(self.allocator, cont);
        }

        // Validate each branch group
        var it = branch_groups.iterator();
        while (it.next()) |entry| {
            const branch_name = entry.key_ptr.*;
            const branch_continuations = entry.value_ptr.items;

            // If only one continuation for this branch, no validation needed
            if (branch_continuations.len == 1) continue;

            // Multiple continuations for same branch - validate when-clause exhaustiveness
            var else_count: usize = 0;
            for (branch_continuations) |cont| {
                if (cont.condition == null) {
                    else_count += 1;
                }
            }

            if (else_count == 0) {
                // RULING 2+: an EFFECT branch needs no else — guards are
                // per-fire filters, and an unmatched fire is a no-op by
                // nature. True for optional effects since 220_019; extended
                // to required effects by the 220_039 ruling (a guarded
                // handler IS handling — `|` outcomes still require an else:
                // the result must route somewhere).
                if (isEffectBranchGroup(declared, branch_name, branch_continuations)) continue;

                // ERROR: Not exhaustive - missing else case
                log.debug("ERROR: Branch '{s}' has {d} when-clauses but no else case (non-exhaustive)\n", .{ branch_name, branch_continuations.len });
                try self.reporter.addError(.KORU050, location.line, location.column, "branch '{s}' has multiple when-clauses but no else case - add one continuation without 'when'", .{branch_name});
            } else if (else_count > 1) {
                // Void `!` effect multicast: N unguarded effect handlers are
                // subscribe-all (composition), not exclusive "elses". Matches
                // branch_checker.firstDuplicateSibling (effect links may
                // repeat). Resume-typed effects and `|` outcomes stay exclusive
                // — those still need exactly one unguarded arm. Mixed
                // when-guards + multiple unguarded elses also stay exclusive.
                if (isVoidEffectMulticastGroup(declared, branch_name, branch_continuations)) continue;

                // ERROR: Ambiguous - multiple else cases
                log.debug("ERROR: Branch '{s}' has {d} else cases (ambiguous)\n", .{ branch_name, else_count });
                try self.reporter.addError(.KORU051, location.line, location.column, "branch '{s}' has {d} continuations without 'when' (ambiguous) - only one else case allowed", .{ branch_name, else_count });
            } else {
                // Exactly one unguarded arm — valid ONLY if it comes LAST.
                //
                // An exclusive group emits as an `if (g) { …; return; }` chain
                // with the unguarded arm as the else, and an else TERMINATES
                // the chain: emitter_helpers.zig stops the group at the first
                // unguarded arm. An unguarded arm in any earlier position
                // therefore deletes every arm after it from the artifact —
                // they are not merely unreachable, they are never emitted.
                //
                // The shape trap this exists to catch: KORU050 above tells you
                // to ADD an unguarded arm when a branch has when-guarded
                // handlers, and where you put it silently decides whether your
                // other arms exist. `! name` with no guard means "a subscriber"
                // when every sibling is unguarded (void multicast, exempted in
                // the else_count > 1 arm) but "the fallback" the moment any
                // sibling is guarded. One spelling, two meanings — so say which
                // is in force rather than resolving it in silence. (400_174)
                const last = branch_continuations[branch_continuations.len - 1];
                if (last.condition != null) {
                    var unguarded_idx: usize = 0;
                    for (branch_continuations, 0..) |cont, i| {
                        if (cont.condition == null) {
                            unguarded_idx = i;
                            break;
                        }
                    }
                    const shadowed = branch_continuations.len - unguarded_idx - 1;
                    log.debug("ERROR: Branch '{s}' unguarded arm at {d} shadows {d} later arm(s)\n", .{ branch_name, unguarded_idx, shadowed });
                    // The unguarded arm is the offender — point at it.
                    const arm_loc = branch_continuations[unguarded_idx].location;
                    const report_loc = if (arm_loc.line != 0) arm_loc else location;
                    try self.reporter.addError(.KORU053, report_loc.line, report_loc.column, "branch '{s}': the unguarded handler is #{d} of {d}, so the {d} when-guarded handler(s) after it are unreachable - an unguarded arm is the else of an exclusive group and must come last", .{ branch_name, unguarded_idx + 1, branch_continuations.len, shadowed });
                }
            }
        }
    }

    /// RULING 2 predicate: is this branch group an OPTIONAL EFFECT branch?
    /// True when the group's handlers are effect (`!`) continuations AND the
    /// declared branch of that name is both `.effect` and `.is_optional`. Such
    /// a branch requires no unguarded else — guards that all miss simply leave
    /// the optional effect unhandled, which its contract allows.
    fn isEffectBranchGroup(
        declared: []const ast.Branch,
        branch_name: []const u8,
        group: []const *const ast.Continuation,
    ) bool {
        // Handlers must actually be effect continuations.
        for (group) |cont| {
            if (cont.kind != .effect) return false;
        }
        for (declared) |b| {
            if (!std.mem.eql(u8, b.name, branch_name)) continue;
            return b.kind == .effect;
        }
        return false;
    }

    /// Void-effect multicast: every handler is an unguarded `!` arm and the
    /// declared branch is a non-resuming effect. N such arms all fire (400_173);
    /// KORU051 must not treat them as competing elses. Resume-typed effects
    /// and `|` outcomes are exclusive — one unguarded arm only.
    fn isVoidEffectMulticastGroup(
        declared: []const ast.Branch,
        branch_name: []const u8,
        group: []const *const ast.Continuation,
    ) bool {
        for (group) |cont| {
            if (cont.kind != .effect) return false;
            if (cont.condition != null) return false;
        }
        for (declared) |b| {
            if (!std.mem.eql(u8, b.name, branch_name)) continue;
            if (b.kind != .effect) return false;
            if (b.resume_type != null) return false;
            if (b.resume_arms != null) return false;
            return true;
        }
        // No decl in hand — still all unguarded effects at this site; treat as
        // multicast so a missing decl doesn't invent exclusive ambiguity.
        return true;
    }

    /// Validate branch coverage: all required branches must be handled
    /// NOTE: This check should only run AFTER transforms are applied (mode == .all)
    /// because transform events replace flows entirely.
    fn validateBranchCoverage(self: *FlowChecker, flow: *const ast.Flow, location: errors.SourceLocation) !void {
        try self.validateCoverageAt(&flow.inv().path, flow.body.continuations, location, true);
    }

    /// Walk the chain. Every continuation whose step is an invocation is itself
    /// a call site, and owes its callee's required branches exactly as the flow
    /// head does. Without this walk the coverage wall reaches one invocation
    /// deep: an unhandled branch anywhere after the head binds the whole branch
    /// union to a name and rides into emission, where the author meets a Zig
    /// error about a type they never wrote (510_109).
    fn validateChainCoverage(self: *FlowChecker, cont: *const ast.Continuation, report_missing: bool) anyerror!void {
        // Same short-circuit the other structural checks apply: a grafted
        // subtree is the transform's own output, not user syntax.
        if (cont.is_transformed_subtree) return;

        // Both spellings of "a call happens here". A fold head
        // (`#loop step(...)`) is a call site exactly as much as a bare
        // invocation is, and checking only the latter would repeat the very
        // fault this walk exists to fix, one form over.
        if (cont.node) |n| {
            switch (n) {
                .invocation => |inv| try self.validateCoverageAt(&inv.path, cont.continuations, cont.location, report_missing),
                .label_with_invocation => |lwi| try self.validateCoverageAt(&lwi.invocation.path, cont.continuations, cont.location, report_missing),
                else => {},
            }
        }

        for (cont.continuations) |*nested| {
            try self.validateChainCoverage(nested, report_missing);
        }
    }

    /// Frontend KORU021 for a source-spelled arm name — reported at the arm
    /// itself, listing the callee's declared branch vocabulary. Identical
    /// shape refuses identically (510_125); pins assert KORU021 and
    /// `has no branch '<name>'`.
    fn reportUnknownArm(
        self: *FlowChecker,
        path: *const ast.DottedPath,
        declared: []const branch_checker.BranchChecker.DeclaredBranch,
        continuations: []const ast.Continuation,
        branch_name: []const u8,
        location: errors.SourceLocation,
    ) !void {
        const callee_name = try std.mem.join(self.allocator, ":", path.segments);
        defer self.allocator.free(callee_name);
        var available_buf = std.ArrayList(u8){};
        defer available_buf.deinit(self.allocator);
        for (declared, 0..) |d, i| {
            if (i > 0) try available_buf.appendSlice(self.allocator, ", ");
            try available_buf.appendSlice(self.allocator, d.name);
        }
        const arm_loc = for (continuations) |cont| {
            if (std.mem.eql(u8, cont.branch, branch_name)) break cont.location;
        } else location;
        try self.reporter.addErrorAtLocation(
            .KORU021,
            if (arm_loc.line != 0) arm_loc else location,
            "tor '{s}' has no branch '{s}' (available: {s})",
            .{ callee_name, branch_name, if (available_buf.items.len > 0) available_buf.items else "(none)" },
        );
    }

    /// Coverage for ONE invocation against the continuations that handle it.
    /// Shared by the flow head and every mid-chain call site — a branching
    /// callee owes the same arms wherever it is invoked. `report_missing`
    /// gates KORU022: `.all` reports both classes; the `.frontend` run reports
    /// only unknown arms (KORU021), since transforms and auto-discharge
    /// legitimately synthesize the arms that satisfy missing-branch coverage.
    fn validateCoverageAt(
        self: *FlowChecker,
        path: *const ast.DottedPath,
        continuations: []const ast.Continuation,
        location: errors.SourceLocation,
        report_missing: bool,
    ) !void {
        // Find the event definition for this call site
        const event_decl = self.findEventDecl(path) orelse {
            // Event not found - this is a shape checker error, not flow checker
            // Just skip branch coverage validation
            return;
        };

        // A [transform] callee owns its arm vocabulary: its arms are INPUT the
        // transform consumes (parser grammar alternatives, regex patterns) or
        // forwards onto decls it synthesizes (renderHTML's `| rendered` binds
        // a branch on a decl that does not exist until the transform
        // rebuilds the program — 210_026/210_158). Its user contract is
        // enforced inside the transform (capture's KORU164s), not here.
        if (annotation_parser.hasPart(event_decl.annotations, "transform")) return;

        // `|*` on a callee with no `|` outcomes catches nothing — refuse.
        if (ast.deadCatchall(event_decl.branches, event_decl.return_type != null, continuations) != null) {
            const segs = event_decl.path.segments;
            try self.reporter.addError(
                .KORU026, location.line, location.column,
                "residual arm '|*' on '{s}' has no '|' outcome branches to catch — it routes optional outcome branches only",
                .{if (segs.len > 0) segs[segs.len - 1] else "(unknown)"},
            );
        }

        // Bare-return events (`-> T`) carry no branch tags — only a single unnamed
        // output. Continuations on such callees use produce syntax (`| _ v -> expr`);
        // the `| label` is binding sugar, not a shape-contract tag. Tag-based
        // KORU021/022 coverage does not apply.
        if (event_decl.return_type != null) return;

        // Convert AST branches to BranchChecker format
        var declared = try std.ArrayList(branch_checker.BranchChecker.DeclaredBranch).initCapacity(
            self.allocator,
            event_decl.branches.len,
        );
        defer declared.deinit(self.allocator);

        for (event_decl.branches) |branch| {
            try declared.append(self.allocator, .{
                .name = branch.name,
                .is_optional = branch.is_optional,
                .is_panic = branch.is_panic,
                // kind matters: guards FILTER `!` effects (a guarded handler
                // covers; unmatched fires are no-ops) but only NARROW `|`
                // outcomes — branch_checker's coverage ruling needs it.
                .kind = if (branch.kind == .effect) .effect else .terminal,
            });
        }

        // Convert continuations to BranchChecker format
        var handled = try std.ArrayList(branch_checker.BranchChecker.HandledBranch).initCapacity(
            self.allocator,
            continuations.len,
        );
        defer handled.deinit(self.allocator);

        for (continuations) |*cont| {
            // Skip empty branch names - these are void event chains (|> event())
            // where branches are not explicitly handled
            if (cont.branch.len == 0) continue;

            try handled.append(self.allocator, .{
                .name = cont.branch,
                .has_when_guard = cont.condition != null,
                .is_catchall = cont.is_catchall,
                .kind = if (cont.kind == .effect) .effect else .terminal,
            });
        }

        // Validate using pure BranchChecker (prototype mode relaxes terminal
        // exhaustiveness — the missing arm is a synthesized @panic hole).
        var result = try branch_checker.BranchChecker.validateWithMode(
            self.allocator,
            declared.items,
            handled.items,
            self.prototype_mode,
        );
        defer branch_checker.BranchChecker.freeResult(self.allocator, &result);

        // Report errors for missing branches
        if (report_missing and result.missing_branches.len > 0) {
            const event_name = if (event_decl.path.segments.len > 0)
                event_decl.path.segments[event_decl.path.segments.len - 1]
            else
                "(unknown)";

            for (result.missing_branches) |branch_name| {
                log.debug("ERROR: Required branch '{s}' not handled in flow invoking '{s}'\n", .{ branch_name, event_name });
                // Same kind split as shape_checker's missing-branches loop:
                // a missing `!` arm needs an effect handler, `|` keeps the
                // bare wording.
                var missing_is_effect = false;
                for (declared.items) |d| {
                    if (std.mem.eql(u8, d.name, branch_name)) {
                        missing_is_effect = d.kind == .effect;
                        break;
                    }
                }
                if (missing_is_effect) {
                    try self.reporter.addError(
                        .KORU022,
                        location.line,
                        location.column,
                        "required branch '{s}' not handled - event '{s}' requires an effect handler",
                        .{ branch_name, event_name },
                    );
                } else {
                    try self.reporter.addError(
                        .KORU022,
                        location.line,
                        location.column,
                        "required branch '{s}' not handled - event '{s}' requires this branch",
                        .{ branch_name, event_name },
                    );
                }
            }
        }

        // Report errors for unknown branches
        for (result.unknown_branches) |branch_name| {
            log.debug("ERROR: Unknown branch '{s}' - event has no such branch\n", .{branch_name});
            if (self.mode == .frontend) {
                try self.reportUnknownArm(path, declared.items, continuations, branch_name, location);
                continue;
            }
            try self.reporter.addError(
                .KORU021,
                location.line,
                location.column,
                "unknown branch '{s}' - event has no such branch",
                .{branch_name},
            );
        }

        // The head/chain sweep reports every call site before failing, so the
        // bail-out lives with the caller rather than here.
    }

    /// KORU206 — a `#L` fold whose every terminal arm ends in a `@L`
    /// self-jump can never exit: the handler is re-dispatched forever.
    /// (An external fuzzer drove exactly this — an exit arm whose
    /// continuation was the jump — and watched `| done` re-fire 14.5M
    /// times.) Effect (`!`) arms are resume callbacks that never reach the
    /// dispatch switch, so they cannot be the exit. The analysis
    /// over-approximates "can exit" — anything it cannot prove loops is
    /// treated as an exit, so it only refuses folds that are statically
    /// infinite.
    fn validateFoldExits(self: *FlowChecker, flow: *const ast.Flow) !void {
        if (flow.pre_label) |label| {
            try self.checkFoldArmsExit(label, flow.body.continuations, flow.location);
        }
        try self.checkNestedFoldAnchors(flow.body.continuations);
    }

    const FoldPathOutcome = struct {
        escapes: bool, // a path leaves the fold entirely (jump to an outer label)
        completes: bool, // a path reaches the position after the fold (arm end / next step / produce)
    };

    fn checkFoldArmsExit(self: *FlowChecker, label: []const u8, arms: []const ast.Continuation, location: errors.SourceLocation) !void {
        var saw_terminal_arm = false;
        var can_exit = false;
        var inners = std.StringHashMap(void).init(self.allocator);
        defer inners.deinit();
        for (arms) |*arm| {
            if (arm.kind == .effect) continue; // resume callbacks never reach the dispatch switch
            saw_terminal_arm = true;
            const r = self.foldContOutcome(arm, label, &inners);
            if (r.escapes or r.completes) {
                can_exit = true;
                break;
            }
        }
        if (saw_terminal_arm and !can_exit) {
            try self.reporter.addErrorAtLocationWithHint(
                .KORU206,
                location,
                "fold '#{s}' can never exit — every arm jumps back with '@{s}'",
                .{ label, label },
                "an arm exits the fold by NOT jumping: end it with `|>` (continue to a step), `->` (produce a value), or `_` (terminate)",
                .{},
            );
        }
    }

    fn checkNestedFoldAnchors(self: *FlowChecker, conts: []const ast.Continuation) !void {
        for (conts) |*cont| {
            if (cont.is_transformed_subtree) continue;
            if (cont.node) |*n| {
                switch (n.*) {
                    .label_with_invocation => |*lwi| {
                        if (lwi.is_declaration) {
                            try self.checkFoldArmsExit(lwi.label, cont.continuations, cont.location);
                        }
                    },
                    .conditional => |*cd| for (cd.branches) |*br| {
                        try self.checkNestedFoldAnchors(br.body);
                    },
                    .foreach => |*fe| for (fe.branches) |*br| {
                        try self.checkNestedFoldAnchors(br.body);
                    },
                    .switch_result => |*sr| for (sr.branches) |*br| {
                        try self.checkNestedFoldAnchors(br.body);
                    },
                    else => {},
                }
            }
            try self.checkNestedFoldAnchors(cont.continuations);
        }
    }

    fn isFoldJumpTarget(name: []const u8, label: []const u8, inners: *std.StringHashMap(void)) bool {
        return std.mem.eql(u8, name, label) or inners.contains(name);
    }

    /// KORU211 — a flow-head `#L` anchor may only wrap a call that exists at
    /// runtime. `flow.pre_label` is the parser's lift of `#L` OFF the
    /// invocation — a transform head can never carry it into its rewrite, so
    /// the fold's re-dispatch target vanishes and every `@L` dangles into
    /// emitted Zig. Returns true when the refusal fired (caller short-
    /// circuits the flow's other judgments — one defect, one diagnostic).
    fn checkLabelAnchorsRuntime(self: *FlowChecker, flow: *const ast.Flow, location: errors.SourceLocation) !bool {
        const label = flow.pre_label orelse return false;
        const hn = flow.body.node orelse return false;
        if (hn != .invocation) return false;
        if (!self.invocationIsCompileTimeOnly(&hn.invocation.path)) return false;
        try self.refuseLabelOnCompileTimeCall(label, &hn.invocation.path, location);
        return true;
    }

    /// True when the invocation resolves to a decl the compile-time pipeline
    /// consumes — a transform rewrites the site, a keyword lowers, a
    /// declaration acts at its site, a [norun]/[comptime] tor emits no
    /// runtime call. A dual-mode decl ([comptime|runtime]) DOES materialize
    /// a runtime invocation, so `runtime` stands the rule down.
    fn invocationIsCompileTimeOnly(self: *FlowChecker, path: *const ast.DottedPath) bool {
        const decl = self.findEventDecl(path) orelse return false;
        const a = decl.annotations;
        if (annotation_parser.hasPart(a, "runtime")) return false;
        return annotation_parser.hasPart(a, "transform") or
            annotation_parser.hasPart(a, "keyword") or
            annotation_parser.hasPart(a, "declaration") or
            annotation_parser.hasPart(a, "norun") or
            annotation_parser.hasPart(a, "comptime");
    }

    fn refuseLabelOnCompileTimeCall(self: *FlowChecker, label: []const u8, path: *const ast.DottedPath, location: errors.SourceLocation) !void {
        const callee = try path.qualifiedAlloc(self.allocator);
        defer self.allocator.free(callee);
        try self.reporter.addErrorAtLocationWithHint(
            .KORU211,
            location,
            "label '#{s}' anchors '{s}' — a keyword/comptime/transform call is consumed at compile time, so there is no runtime invocation for '@{s}' to re-dispatch to",
            .{ label, callee, label },
            "a label may only anchor a call that exists at runtime — anchor '#{s}' on a runtime tor invocation instead",
            .{label},
        );
    }

    fn foldContsOutcome(self: *FlowChecker, conts: []const ast.Continuation, label: []const u8, inners: *std.StringHashMap(void)) FoldPathOutcome {
        var out = FoldPathOutcome{ .escapes = false, .completes = false };
        for (conts) |*c| {
            if (c.is_transformed_subtree) {
                // A grafted subtree is opaque to this walk — assume it can exit
                // rather than risk refusing a working program.
                out.escapes = true;
                out.completes = true;
                continue;
            }
            const r = self.foldContOutcome(c, label, inners);
            out.escapes = out.escapes or r.escapes;
            out.completes = out.completes or r.completes;
        }
        return out;
    }

    /// Whether control flowing through `cont` can leave the `#label` fold.
    /// A jump to `label` (or to an inner fold declared below this point)
    /// re-dispatches and never exits; a jump to any other label jumps out of
    /// the fold entirely; anything else — a step, a produce, a terminal —
    /// either completes the arm (exits) or falls through to the
    /// continuation's own dispatch.
    fn foldContOutcome(self: *FlowChecker, cont: *const ast.Continuation, label: []const u8, inners: *std.StringHashMap(void)) FoldPathOutcome {
        var esc = false;
        var comp = false;
        if (cont.node) |*n| {
            switch (n.*) {
                .label_jump => |*lj| esc = !isFoldJumpTarget(lj.label, label, inners),
                .label_apply => |l| esc = !isFoldJumpTarget(l, label, inners),
                .label_with_invocation => |*lwi| {
                    if (!lwi.is_declaration) {
                        esc = !isFoldJumpTarget(lwi.label, label, inners);
                    } else {
                        // Nested `#M` anchor: its arms are an inner fold. A jump
                        // to M loops internally; an M arm that completes exits
                        // M and continues this arm — an exit of the outer fold.
                        inners.put(lwi.label, {}) catch {};
                        defer _ = inners.remove(lwi.label);
                        const inner = self.foldContsOutcome(cont.continuations, label, inners);
                        return .{ .escapes = inner.escapes, .completes = inner.escapes or inner.completes };
                    }
                },
                .conditional => |*cd| {
                    var has_else = false;
                    for (cd.branches) |*br| {
                        if (std.mem.eql(u8, br.name, "else")) has_else = true;
                        const r = self.foldContsOutcome(br.body, label, inners);
                        esc = esc or r.escapes;
                        comp = comp or r.completes;
                    }
                    if (!has_else) comp = true; // implicit else falls through
                },
                .foreach => |*fe| {
                    // `each` and `done` are not alternatives for exit: `each`
                    // ending falls into `done` when iteration finishes, so the
                    // arm exits the fold only if `done` can complete (or there
                    // is no `done` and the loop end falls through). Either
                    // body can still JUMP OUT to an outer label — an escape.
                    var has_done = false;
                    for (fe.branches) |*br| {
                        const r = self.foldContsOutcome(br.body, label, inners);
                        esc = esc or r.escapes;
                        if (std.mem.eql(u8, br.name, "done")) {
                            has_done = true;
                            comp = comp or r.completes;
                        }
                    }
                    if (!has_done) comp = true;
                },
                else => comp = true, // leaf step, produce, opaque construct — completes
            }
        } else {
            comp = true;
        }
        if (!comp) return .{ .escapes = esc, .completes = false };
        if (cont.continuations.len == 0) return .{ .escapes = esc, .completes = true };
        const after = self.foldContsOutcome(cont.continuations, label, inners);
        return .{ .escapes = esc or after.escapes, .completes = after.completes };
    }

    /// Find an event declaration by path
    fn findEventDecl(self: *FlowChecker, path: *const ast.DottedPath) ?*const ast.EventDecl {
        const items = self.ast_items orelse return null;

        const wanted_module = path.module_qualifier;

        // Helper to check if module qualifiers match
        const modulesMatch = struct {
            fn check(wanted: ?[]const u8, event_module: ?[]const u8) bool {
                // If no module qualifier was specified in the lookup, match any
                const w = wanted orelse return true;
                const e = event_module orelse return false;
                return std.mem.eql(u8, w, e);
            }
        }.check;

        // Helper to check if ALL path segments match (not just the last one)
        const pathsMatch = struct {
            fn check(wanted_segs: []const []const u8, event_segs: []const []const u8) bool {
                if (wanted_segs.len != event_segs.len) return false;
                for (wanted_segs, event_segs) |w, e| {
                    if (!std.mem.eql(u8, w, e)) return false;
                }
                return true;
            }
        }.check;

        for (items) |*item| {
            switch (item.*) {
                .event_decl => |*event| {
                    // Check if FULL path matches AND module qualifiers match
                    if (pathsMatch(path.segments, event.path.segments) and
                        modulesMatch(wanted_module, event.path.module_qualifier))
                    {
                        return event;
                    }
                },
                .module_decl => |*module| {
                    // Search in imported modules
                    for (module.items) |*module_item| {
                        switch (module_item.*) {
                            .event_decl => |*event| {
                                // Check FULL path match AND module qualifier
                                if (pathsMatch(path.segments, event.path.segments) and
                                    modulesMatch(wanted_module, event.path.module_qualifier))
                                {
                                    return event;
                                }
                            },
                            else => {},
                        }
                    }
                },
                else => {},
            }
        }

        return null;
    }

    fn sameModule(a: ?[]const u8, b: ?[]const u8) bool {
        if (a == null or b == null) return a == null and b == null;
        return std.mem.eql(u8, a.?, b.?);
    }

    /// Arm vocabulary for a TRANSFORM invocation: every branch declared by any
    /// tor sharing the invoked decl's module — its own plus siblings'.
    /// A transform's `!`/`|` arms are forwarded to decls the transform owns
    /// (`vaxis:run` transplants `!` arms onto a generated `step` call), so the
    /// optionality an arm name carries lives on a sibling, not the invoked
    /// decl. The callers' rules only fire on OPTIONAL matches, so widening the
    /// set is safe: a data arm (a regex pattern, a parser alternative) names
    /// no declared branch and can never match.
    fn moduleArmVocabulary(self: *FlowChecker, invoked: ?*const ast.EventDecl) ![]const ast.Branch {
        const decl = invoked orelse return &.{};
        const module = decl.path.module_qualifier;
        const items = self.ast_items orelse return decl.branches;
        var out: std.ArrayList(ast.Branch) = .empty;
        for (items) |*item| {
            switch (item.*) {
                .event_decl => |*ev| {
                    if (sameModule(ev.path.module_qualifier, module))
                        try out.appendSlice(self.allocator, ev.branches);
                },
                .module_decl => |*m| {
                    for (m.items) |*mi| {
                        if (mi.* == .event_decl and sameModule(mi.event_decl.path.module_qualifier, module))
                            try out.appendSlice(self.allocator, mi.event_decl.branches);
                    }
                },
                else => {},
            }
        }
        return out.items;
    }

    /// Check for duplicate branch handlers at the same level. The RULE lives in
    /// BranchChecker.firstDuplicateSibling (the single source of truth shared
    /// with ShapeChecker): effect (`!`) links may repeat freely; a terminal
    /// (`|`) branch allows at most one unguarded handler per level; guards and
    /// catch-alls never count. This adapter only converts siblings, reports at
    /// the offending continuation's own source location, and recurses — it
    /// NEVER returns a raw error (the reporter carries the failure; callers
    /// fail via the standard hasErrors → FlowValidationFailed path). Returns
    /// true when any duplicate was reported, so the caller can short-circuit
    /// judgments that would re-describe the same defect.
    fn checkDuplicateBranchHandlers(self: *FlowChecker, continuations: []const ast.Continuation, location: errors.SourceLocation) !bool {
        var found = false;
        var handled = try branch_checker.BranchChecker.handledFromContinuations(self.allocator, continuations);
        defer handled.deinit(self.allocator);

        if (branch_checker.BranchChecker.firstDuplicateSibling(handled.items)) |dup| {
            // Point at the duplicate handler itself; fall back to the flow's
            // location when the continuation carries no coordinates (synthesized
            // nodes).
            const cont = continuations[dup.index];
            const loc = if (cont.location.line != 0) cont.location else location;
            if (dup.name.len == 0) {
                try self.reporter.addErrorAtLocation(
                    .SHAPE002,
                    loc,
                    branch_checker.BranchChecker.duplicate_unnamed_msg,
                    .{},
                );
            } else {
                try self.reporter.addErrorAtLocation(
                    .SHAPE002,
                    loc,
                    branch_checker.BranchChecker.duplicate_terminal_fmt,
                    .{dup.name},
                );
            }
            found = true;
        }

        // Recursively check nested continuations
        for (continuations) |cont| {
            // A transformed subtree (capture's grafted `''` void-chain) carries
            // the transform exemption — its synthesized children are not
            // user-authored branches, so the duplicate-handler rule does not
            // apply. Mirrors the flow-level `is_transform_flow` skip.
            if (cont.is_transformed_subtree) continue;
            if (cont.continuations.len > 0) {
                if (try self.checkDuplicateBranchHandlers(cont.continuations, location)) {
                    found = true;
                }
            }
        }

        return found;
    }
};

// Tests

test "when-clause exhaustiveness - single continuation" {
    const allocator = std.testing.allocator;
    var reporter = try errors.ErrorReporter.init(allocator, "test.kz", "");
    defer reporter.deinit();

    var checker = try FlowChecker.init(allocator, &reporter);
    defer checker.deinit();

    const continuations = [_]ast.Continuation{
        .{ .branch = "high", .binding = null, .condition = null, .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
    };

    const location = errors.SourceLocation{ .file = "test.kz", .line = 1, .column = 1 };
    try checker.validateWhenClauseExhaustiveness(&continuations, location, &.{});

    try std.testing.expect(!reporter.hasErrors());
}

test "when-clause exhaustiveness - valid with else" {
    const allocator = std.testing.allocator;
    var reporter = try errors.ErrorReporter.init(allocator, "test.kz", "");
    defer reporter.deinit();

    var checker = try FlowChecker.init(allocator, &reporter);
    defer checker.deinit();

    const continuations = [_]ast.Continuation{
        .{ .branch = "high", .binding = null, .condition = "h.x > 10", .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
        .{ .branch = "high", .binding = null, .condition = "h.x > 5", .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
        .{ .branch = "high", .binding = null, .condition = null, .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
    };

    const location = errors.SourceLocation{ .file = "test.kz", .line = 1, .column = 1 };
    try checker.validateWhenClauseExhaustiveness(&continuations, location, &.{});

    try std.testing.expect(!reporter.hasErrors());
}

test "when-clause exhaustiveness - missing else" {
    const allocator = std.testing.allocator;
    var reporter = try errors.ErrorReporter.init(allocator, "test.kz", "");
    defer reporter.deinit();

    var checker = try FlowChecker.init(allocator, &reporter);
    defer checker.deinit();

    const continuations = [_]ast.Continuation{
        .{ .branch = "high", .binding = null, .condition = "h.x > 10", .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
        .{ .branch = "high", .binding = null, .condition = "h.x > 5", .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
    };

    const location = errors.SourceLocation{ .file = "test.kz", .line = 1, .column = 1 };
    try checker.validateWhenClauseExhaustiveness(&continuations, location, &.{});

    try std.testing.expect(reporter.hasErrors());
}

test "when-clause exhaustiveness - ambiguous else" {
    const allocator = std.testing.allocator;
    var reporter = try errors.ErrorReporter.init(allocator, "test.kz", "");
    defer reporter.deinit();

    var checker = try FlowChecker.init(allocator, &reporter);
    defer checker.deinit();

    const continuations = [_]ast.Continuation{
        .{ .branch = "high", .binding = null, .condition = "h.x > 10", .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
        .{ .branch = "high", .binding = null, .condition = null, .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
        .{ .branch = "high", .binding = null, .condition = null, .node = null, .indent = 0, .continuations = &[_]ast.Continuation{} },
    };

    const location = errors.SourceLocation{ .file = "test.kz", .line = 1, .column = 1 };
    try checker.validateWhenClauseExhaustiveness(&continuations, location, &.{});

    try std.testing.expect(reporter.hasErrors());
}

fn isIdentifierChar(c: u8) bool {
    return (c >= 'a' and c <= 'z') or
        (c >= 'A' and c <= 'Z') or
        (c >= '0' and c <= '9') or
        c == '_';
}

/// Bare `string` or `String` after stripping pointer/optional/consume
/// prefixes, a trailing phantom, and a module qualifier. The KORU095
/// owner — not a foreign presence claim, not a host slice.
fn paramTypeIsKoruString(type_str: []const u8) bool {
    var t = std.mem.trim(u8, type_str, " \t");
    while (t.len > 0 and (t[0] == '*' or t[0] == '?' or t[0] == '!')) {
        t = std.mem.trim(u8, t[1..], " \t");
    }
    if (std.mem.indexOfScalar(u8, t, '<')) |lt| t = std.mem.trim(u8, t[0..lt], " \t");
    if (std.mem.lastIndexOfScalar(u8, t, ':')) |ci| t = std.mem.trim(u8, t[ci + 1 ..], " \t");
    return std.mem.eql(u8, t, "string") or std.mem.eql(u8, t, "String");
}

test "KORU095 owner is a Koru string type, not a foreign entry" {
    try std.testing.expect(paramTypeIsKoruString("string"));
    try std.testing.expect(paramTypeIsKoruString("*std/string:String<view>"));
    try std.testing.expect(paramTypeIsKoruString("!String"));
    try std.testing.expect(!paramTypeIsKoruString("*File"));
    try std.testing.expect(!paramTypeIsKoruString("i64"));
}

/// Word-bounded `anytype` scan over a type string — catches the qualifier in
/// `anytype`, `*anytype`, `?anytype`, `[]anytype`, and record text
/// `{ v: anytype }` without matching a longer identifier containing the
/// letters.
fn typeTextHasAnytype(text: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text, i, "anytype")) |pos| {
        const end = pos + "anytype".len;
        const before_ok = pos == 0 or !isIdentifierChar(text[pos - 1]);
        const after_ok = end >= text.len or !isIdentifierChar(text[end]);
        if (before_ok and after_ok) return true;
        i = pos + 1;
    }
    return false;
}

fn pathSegmentsEqual(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |sa, sb| {
        if (!std.mem.eql(u8, sa, sb)) return false;
    }
    return true;
}

fn containsIdentifier(text: []const u8, ident: []const u8) bool {
    var idx: usize = 0;
    while (idx < text.len) {
        const remaining = text[idx..];
        const pos_opt = std.mem.indexOf(u8, remaining, ident) orelse return false;
        const start = idx + pos_opt;
        const end = start + ident.len;

        const valid_start = start == 0 or !isIdentifierChar(text[start - 1]);
        const valid_end = end >= text.len or !isIdentifierChar(text[end]);

        if (valid_start and valid_end) return true;
        idx = end;
    }
    return false;
}
