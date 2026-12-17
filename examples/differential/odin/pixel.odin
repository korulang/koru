package pixel

// Ordinary Odin. The test adapter is generated separately.
invert_byte :: proc "contextless" (value: i32) -> i32 {
    return 255 - value
}
