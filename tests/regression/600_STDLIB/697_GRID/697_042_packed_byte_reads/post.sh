set -eu
test "$(./output)" = "67305985 769 812 32768 9223372054085107968"
sed -n '/pub const read_event = struct {/,/^    };/p' output_emitted.zig | grep -q 'mem.readInt(u32, bytes'
if sed -n '/pub const gap_event = struct {/,/^    };/p' output_emitted.zig | grep -q 'mem.readInt'; then exit 1; fi
grep -q 'mem.readInt(u16, bytes' output_emitted.zig
grep -q 'mem.readInt(u64, bytes' output_emitted.zig
