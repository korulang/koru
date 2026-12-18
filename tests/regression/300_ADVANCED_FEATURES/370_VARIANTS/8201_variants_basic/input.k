// Test 815: Variant multi-target compilation
// Tests |variant syntax for target-specific implementations

// Event: Pure interface (no variant)
pub tor compute { }

// GPU implementation (body is opaque to parser)
proc compute|gpu {
    // In real usage, this would be GLSL/CUDA code
    // For this test, we just verify the syntax is accepted
    return .done;
}

// JavaScript implementation
proc compute|js {
    // In real usage, this would be JavaScript code
    return .done;
}

// Zig explicit target
proc compute|zig {
    return .done;
}

// Test default proc without variant (should still work)
pub tor greet { }

proc greet|zig {
    return .done;
}
