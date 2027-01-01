set -eu
test "$(./output)" = "301 402 602 1608 8"
sed -n '/pub const step_event = struct {/,/^    };/p' output_emitted.zig | grep -q '__koru_self_loop: for'
sed -n '/pub const single_event = struct {/,/^    };/p' output_emitted.zig | grep -q '__koru_self_loop: while'
