// The scalar ABI must reject slices even if the C body ignores its input.
pub tor measure { text: string } -> i32
proc measure|zig { return @intCast(text.len); }
proc measure|c { return 0; }
