// std/args — Command-line argument access
//
// Zig, C, JavaScript and C# use the same indexing. The program or script
// occupies index 0. The first user argument is at index 1, even under Node.
// Koru imposes no fixed argument count beyond the host's launch limits.

// Get all arguments (including the program name at index 0).
pub tor all {} -> [][:0]u8

// Count all entries, including the program name.
pub tor count {} -> usize

// Return out-of-bounds for any index at or beyond count().
pub tor get { index: usize }
| arg [:0]u8
| out-of-bounds

// Skip the program name and get the remaining arguments.
pub tor rest {} -> [][:0]u8
