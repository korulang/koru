package pixel

// Application-owned C binding used by the adapter tests. The provider carries
// no C library declarations of its own.
foreign import libc "system:c"
foreign libc {
    dup :: proc "c" (fd: i32) -> i32 ---
    exit :: proc "c" (status: i32) ---
}
