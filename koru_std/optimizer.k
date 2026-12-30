// Default backend, between test generation and emission (compiler.kz).
// Override std/optimizer:optimize to replace this stage.
//
// The two walks share one eligibility decision. Read optimizations/loops.kz
// for the per-site dispatch and its parts for the proofs and replacements.
// kernels.kz is a reserved pass-through. It performs no fusion.
//
// Earlier: compiler.kz / elaborate runs collapse-recursion (compiler.collapse.kz)
// before unroll-recursion (compiler.unroll.kz) and template expansion.
// Later: compiler.emission.kz strips dead code before target selection.
// Zig emission also lowers inline remainders (src/codegen_utils.zig),
// grid trees, small keys and recursive segments (src/emitter_helpers.zig).

[comptime]

import std/compiler
import std/optimizations/kernels
import std/optimizations/loops
import std/optimize
import std/todo
part todo

[comptime|abstract] pub tor optimize { ctx: std/compiler:CompilerContext } -> std/compiler:CompilerContext

std/optimize(kernels) { category: kernels }
std/optimize(loops) { category: loops, run-after: kernels }

pub tor kernels { ctx: std/compiler:CompilerContext } -> std/compiler:CompilerContext
kernels = std/optimizations/kernels:optimize(ctx): done -> done

pub tor loops { ctx: std/compiler:CompilerContext } -> std/compiler:CompilerContext
loops = std/optimizations/loops:optimize(ctx): done -> done

optimize = std/optimize:schedule(ctx): done -> done
