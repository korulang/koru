#!/usr/bin/env bash
# Exercise the actual generated flag/pi/v reader, including a miss after
# a successful prefix. A parser that only ever falls back must fail too.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/parser.zig" <<'PY'
from pathlib import Path
import re, sys

source = Path("output_emitted.zig").read_text()
site = re.search(r'const __JP(_\d+_\d+)_0 = struct \{ flag: bool, pi: f64, v: i64,', source)[1]
start = source.index("const __JE" + site + " =")
end = source.index("\n", source.index("fn __jparse" + site + "(", start))
parser = source[start:end].replace(site, "")
assert parser.index(r'__jlit(s, p, "\"flag\":")') < parser.index("const __k =")
assert "__jsmall(f64," in parser and "__jsmall(i64," in parser
Path(sys.argv[1]).write_text(parser + r'''

const std = @import("std");
test "ordered keys, fallback, numeric limits and malformed suffixes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var e: __JE = undefined;
    for ([_][]const u8{
        \\{"flag":true,"pi":0.125,"v":42}
        ,
        \\{"flag":true,"unknown":"1234567\"tail","v":42,"pi" :1.25e-1}
        ,
        \\{"v":-1,"pi":0.125,"flag":true,"v":42}
        ,
    }) |doc| {
        const v = __jparse(doc, a, &e) orelse return error.UnexpectedRejection;
        try std.testing.expect(v.flag and v.pi == 0.125 and v.v == 42);
    }
    const limit = __jparse("{\"flag\":false,\"pi\":-1.25,\"v\":9223372036854775807}", a, &e).?;
    try std.testing.expect(!limit.flag and limit.pi == -1.25 and limit.v == std.math.maxInt(i64));
    for ([_][]const u8{ "1.5}", "9223372036854775808}", "1,}", "1,\"x\":}", "1" }) |tail| {
        const doc = try std.mem.concat(a, u8, &.{ "{\"flag\":true,\"pi\":1,\"v\":", tail });
        try std.testing.expect(__jparse(doc, a, &e) == null);
    }
}
''')
PY
zig test "$tmp/parser.zig" -O ReleaseSafe
