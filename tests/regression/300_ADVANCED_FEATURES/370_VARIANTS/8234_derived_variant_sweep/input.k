import std/testing

pub tor twice { value: i32 } -> i32

[pure] proc twice|zig {
    return value * 2;
}

[pure] proc twice|lean {
    value * 2
}

[pure] proc twice|c { return value * 2; }

[pure] proc twice|llvm {
    %r = mul i32 %value, 2
    ret i32 %r
}

[pure] proc twice|mlir {
    %two = arith.constant 2 : i32
    %r = arith.muli %value, %two : i32
    return %r : i32
}

test.property.equivalent { twice }
