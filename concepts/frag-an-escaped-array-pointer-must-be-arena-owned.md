# An escaped *const [N]i64 must be arena-owned — &local is a defect class

Under the array-pointer migration, every `*const [N]i64` that leaves an
emitted handler — returned in an Output, stored into stream state, or
bound across a call boundary — must reference cow-arena memory. Binding
`&local` (a stack array, a stack Context field, a dead frame slot)
produces a dangling backing that reads repurposed stack contents:
counters one call, return addresses the next.

The admission-projection wrapper was the last un-ported emission path:
its terminal return handed out `&__koru_projection_ctx.<field>` for
array-typed state. scale600 read `prioractivationkeys[0]` as a text
pointer on the terminal call — the stack slot a deeper frame had reused.
Fixed by materializing (`__koru_materialize_array`) at the return site;
the admit path's `&ctx.field` into the handler stays, because handlers
do not retain inputs.

Open question: audit every other emitter that can place `&` of a
non-arena lvalue into a `*const [N]i64` position — the defect class is
"pointer escape", not "capture cell".
