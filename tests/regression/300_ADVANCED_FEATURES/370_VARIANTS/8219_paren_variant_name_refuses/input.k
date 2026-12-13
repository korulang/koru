// Test 8219: Parens are not legal in variant names.
// MUST_ERROR: PARSE003 - `~proc ping|zig(godot)` must be refused with a
// teaching diagnostic pointing at the bracket qualifier syntax.
//
// `(` opens the invocation arg list, so a qualifier rides in brackets:
// `|zig[godot]`. The paren spelling is dead — it once parsed as a variant
// literally named "zig(godot)" and parked tests for months.

proc ping|zig(godot) {
    return 0;
}
