// Test 8215: Subflow variant with continuations.
//
// Shape: `event|variant = invocation(args) | branch binding |> result_constructor`
// Combines the variant-arm declaration (new, established by 8213/8214) with
// the subflow-with-continuations shape from 302_subflow_flow (grounded passing test).
//
// Currently expected to trip the @compileError marker in visitor_emitter.zig
// because the variant emission loop only handles continuations.len == 0.

import std/io
import std/build


tor greet { value: i32 }
| final i32

// Two helper events with proc bodies, copied from 302_subflow_flow.
tor double { value: i32 } -> i32

proc double|zig {
    return value * 2;
}

tor identity { value: i32 } -> i32

proc identity|zig {
    return value;
}

// Default unvariant arm — passes value through.
greet = identity(value): r => final r

// Variant arm — doubles. Same shape as the default arm but |two-tagged.
greet|two = double(value): r => final r

// Register the |two variant.
std/build:variants {
    "input:greet": "two"
}
| configured _ |> _
| skipped _ |> _
| invalid-event _ |> _

tor print-result { value: i32 }

proc print-result|zig {
    const std = @import("std");
    std.debug.print("{}\n", .{value});
}

// Expected: greet(value: 21) picks |two variant → double(21) → 42 → print 42.
greet(value: 21)
| final f |> print-result(value: f)
