// Run python3 odin.py. Every linked implementation is trusted native code.
import std/target
std/target:target(odin) { "emitter": "emit-object", "command": ["python3", "./odin_object.py", "./pixel.odin", "./libc.odin"] }
std/target:target(bend) { "emitter": "emit-object", "command": ["python3", "./providers.py", "bend"] }
std/target:target(fstar) { "emitter": "emit-object", "command": ["python3", "./providers.py", "fstar"] }

pub tor invert { value: i32 } -> i32
// Deliberately unresolved and never called.
proc invert|donkey { yeeha, yeeha }
proc invert|fstar { U.sub 255ul value }
proc invert|bend { (255 - value : U32) }
proc invert|odin { return invert_byte(value) }
proc invert|lean { 255 - value }
proc invert|c { return value ^ 255; }
proc invert|zig { return 255 - value; }

// Duplicate stdout so each iteration owns a real descriptor it must close.
pub tor acquire { source: i32 } -> i32<owned!>
proc acquire|odin {
    fd := dup(source)
    if fd < 0 { exit(2) }
    return fd
}

// Echo the input so the runner can also detect lost or reordered observations.
pub tor emit { fd: i32<owned>, n: i32, o: i32, l: i32, c: i32, z: i32, b: i32, f: i32 } -> i32
proc emit|c {
    extern int dprintf(int, const char *, ...);
    return dprintf(fd, "[%d,%d,%d,%d,%d,%d,%d]\n", n, o, l, c, z, b, f);
}

// A close error matters. Returning its status requires explicit discharge.
tor release { fd: i32<!owned> } -> i32
proc release|zig { return @import("std").c.close(fd); }

tor status { written: i32, closed: i32 }
proc status|zig {
    if (written <= 0 or closed != 0) @import("std").process.exit(2);
}

tor samples {}
! sample i32
| done usize
proc samples|zig {
    const raw = @import("std").posix.getenv("KORU_REPLAY") orelse @import("std").process.exit(2);
    var buf: [65536]u8 = undefined;
    var arena = @import("std").heap.FixedBufferAllocator.init(&buf);
    const inputs = @import("std").json.parseFromSliceLeaky([]i32, arena.allocator(), raw, .{}) catch @import("std").process.exit(2);
    for (inputs) |x| {
        if (x < 0 or x > 255) @import("std").process.exit(2);
        sample(x);
    }
    return .{ .done = inputs.len };
}

samples()
! sample n |> invert|odin(value: n): o
    |> invert|lean(value: n): l
    |> invert|c(value: n): c
    |> invert|zig(value: n): z
    |> invert|bend(value: n): b
    |> invert|fstar(value: n): f
    |> acquire|odin(source: 1): fd
    |> emit|c(fd, n, o, l, c, z, b, f): written
    |> release(fd): closed
    |> status(written, closed)
| done _ |> _
