// Sum of absolute differences between two rows of eight grayscale pixels.
import std/io
import std/build
import std/target

std/target:target(asm) { "emitter": "emit-object", "command": ["python3", "./asm_object.py"] }

pub tor sad8 { a: u64, b: u64 } -> u32

proc sad8|zig {
    const x: [8]u8 = @bitCast(a);
    const y: [8]u8 = @bitCast(b);
    var total: u32 = 0;
    for (x, y) |p, q| total += @max(p, q) - @min(p, q);
    return total;
}

// SIMD control. The largest possible sum is 8 * 255 = 2040.
proc sad8|zig[simd] {
    const x: @Vector(8, u8) = @bitCast(a);
    const y: @Vector(8, u8) = @bitCast(b);
    const diff = @max(x, y) - @min(x, y);
    return @reduce(.Add, @as(@Vector(8, u16), diff));
}

proc sad8|mlir {
    %x = llvm.bitcast %a : i64 to vector<8xi8>
    %y = llvm.bitcast %b : i64 to vector<8xi8>
    %hi = arith.maxui %x, %y : vector<8xi8>
    %lo = arith.minui %x, %y : vector<8xi8>
    %diff = arith.subi %hi, %lo : vector<8xi8>
    %wide = arith.extui %diff : vector<8xi8> to vector<8xi16>
    %sum = "llvm.intr.vector.reduce.add"(%wide) : (vector<8xi16>) -> i16
    %result = arith.extui %sum : i16 to i32
    return %result : i32
}

proc sad8|llvm {
    %x = bitcast i64 %a to <8 x i8>
    %y = bitcast i64 %b to <8 x i8>
    %p = zext <8 x i8> %x to <8 x i16>
    %q = zext <8 x i8> %y to <8 x i16>
    %delta = sub <8 x i16> %p, %q
    %diff = call <8 x i16> @llvm.abs.v8i16(<8 x i16> %delta, i1 false)
    %sum = call i16 @llvm.vector.reduce.add.v8i16(<8 x i16> %diff)
    %result = zext i16 %sum to i32
    ret i32 %result
}

// Apple arm64 C ABI. Widen each absolute byte difference before summing.
proc sad8|asm[aarch64] {
    fmov d0, x0
    fmov d1, x1
    uabdl v0.8h, v0.8b, v1.8b
    addv h0, v0.8h
    fmov w0, s0
    ret
}

[build(metal)]std/build:variants { "input:sad8": "asm[aarch64]" }
[build(vector)]std/build:variants { "input:sad8": "mlir" }
[build(ir)]std/build:variants { "input:sad8": "llvm" }

// All 256 x 256 uniform row pairs, then 65536 deterministic mixed pairs.
tor pixels { i: usize, side: usize } -> u64
proc pixels|zig {
    if (i < 65536) return ((i >> @intCast(side * 8)) & 255) * 0x0101010101010101;
    var x: u64 = (i * 2 + side) *% 0x9e3779b97f4a7c15;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
    return x ^ (x >> 31);
}

tor check { a: u64, b: u64, z: u32, v: u32, m: u32, l: u32, native: u32, selected: u32 }
proc check|zig {
    if (z != v or z != m or z != l or z != native or z != selected or z > 2040) {
        const std = @import("std");
        std.debug.print("a={x} b={x} zig={d} simd={d} mlir={d} llvm={d} asm={d} selected={d}\n", .{ a, b, z, v, m, l, native, selected });
        std.process.exit(1);
    }
}

for(0..131072)
! each i |> pixels(i, side: 0): a
    |> pixels(i, side: 1): b
    |> sad8|zig(a, b): z
    |> sad8|zig[simd](a, b): v
    |> sad8|mlir(a, b): m
    |> sad8|llvm(a, b): l
    |> sad8|asm[aarch64](a, b): native
    |> sad8(a, b): selected
    |> check(a, b, z, v, m, l, native, selected)

std/io:print.ln("sad8: 131072 pairs agree")
