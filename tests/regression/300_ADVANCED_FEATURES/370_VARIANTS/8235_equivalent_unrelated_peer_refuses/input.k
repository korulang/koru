import std/testing

// A C implementation elsewhere in the module cannot witness twice.
pub tor twice { value: i32 } -> i32
[pure] proc twice|zig { return value * 2; }

pub tor triple { value: i32 } -> i32
[pure] proc triple|zig { return value * 3; }
[pure] proc triple|c { return value * 3; }

test.property.equivalent { twice }
