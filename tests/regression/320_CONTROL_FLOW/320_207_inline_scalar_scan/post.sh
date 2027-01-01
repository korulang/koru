set -eu
sed -n '/pub const scan_event = struct {/,/^    };/p' output_emitted.zig | grep -q 'inline fn __koru_handler_impl'
sed -n '/pub const mixed_event = struct {/,/^    };/p' output_emitted.zig | grep -q '^ *fn __koru_handler_impl'
test "$(./output)" = "250000 4"
