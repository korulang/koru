// 690_409 — `==` / `!=` in a `std/store:rule` `when` guard, both outcomes.
//
// The guard lowers inside the qrow unit, whose first binding is the row
// cursor `const __koru_r = row`. An equality between two non-literal
// operands (or a literal-grounded one) rewrites to a labeled block that
// binds its own operand temps — those temps must not reuse `__koru_r` or
// any other name an enclosing emitted scope can hold, or the backend Zig
// refuses the shadow. This pin covers the type-dispatch variant
// (`e.a != e.b`, `e.a == e.b`) and the literal variant (`e.tag == "red"`),
// each against a row where the guard holds and a row where it does not.
import std/io
import std/store

std/store:new(world, capacity: 4) { a: i64, b: i64, tag: char[8] }

std/store:rule(world)
! row { [row]e, [id]h } when e.a != e.b
    |> std/io:print.ln("neq {{ e.a:d }} {{ e.b:d }} {{ e.tag:s }}")

std/store:rule(world)
! row { [row]e, [id]h } when e.a == e.b
    |> std/io:print.ln("eq {{ e.a:d }} {{ e.tag:s }}")

std/store:rule(world)
! row { [row]e, [id]h } when e.tag == "red"
    |> std/io:print.ln("tag-red {{ e.a:d }}")

std/store:insert(world) { a: 1, b: 2, tag: "red" }
| row _ |> _
| full |> _

std/store:insert(world) { a: 5, b: 5, tag: "blue" }
| row _ |> _
| full |> _

std/store:stripe(world)
