---
type: belief
id: frag-runtime-shift-amount-has-no-legal-spelling
provenance: bloom_filter port (xu-crosslang) hit zig `LHS of shift must be a fixed-width integer type, or RHS must be comptime-known`; ledgered as toolchain-gaps #40
ts: 2026-12-05
---

# A runtime shift amount has no legal spelling — pow2 tables are the tax (belief)

`x << n` / `x >> n` with a non-comptime `n` does not survive emission to
the Zig backend. Bitwise `& | ^ ~` are fine on i64; shifts are not. The
workaround every port has independently reinvented: a literal pow2 table
(`P2[i] = 1 << i` for i in 0..63) or comptime shifts only, or arithmetic
mul/div by powers of two (chacha20's rotl).

The ruling: until `@shl`/`@shr` builtins or a legal runtime shift-amount
type exist, bit-twiddling code carries a table tax — and the table itself
has an edge: `1 << 63` overflows i64 literals, so the top cell stores the
two's-complement wrap (`minInt`), which matches Xu's wrap semantics
bit-for-bit. Open question for the fix: does the cs/js emitter surface
already accept runtime shift amounts (making this a Zig-backend-only gap),
or is the restriction in the shared type layer?
