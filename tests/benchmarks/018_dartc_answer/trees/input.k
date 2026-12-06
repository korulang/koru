import std/io
import std/tree
import std/control

// dartc bench trees.dart, ported:
//   make(depth)  -- recursive binary tree of *Node, minted per call
//   count(tree)  -- recursive node count
//   kept = make(16) stays live; depths 4,8,12,16 each counted
//   1 << (16 - depth + 4) times; count(kept) printed last.
// Koru has no GC: dispose(t) after each count is the reclamation the
// Dart version leaves to the collector.

std/tree:node(Node) { left: ?Node, right: ?Node }

pub tor make { depth: i64 } -> *Node<owned!>
make = if(depth > 0)
    | then |> make(depth: depth - 1): l
           |> make(depth: depth - 1): r
           |> std/tree:mint(Node) { left: l, right: r }: h -> h
    | else |> std/tree:mint(Node) { left: null, right: null }: h -> h

pub tor count { t: ?*Node<*> } -> i64
count = if(t != null)
    | then |> count(t: t.?.left): l |> count(t: t.?.right): r -> 1 + l + r
    | else -> 0

pub tor level { dep: i64, iters: usize }
level = capture { s: 0[i64] }
! as acc |> for(0..iters)
    ! each _ |> make(depth: dep): t
        |> count(t): c
        |> std/tree:dispose(t): _
        |> captured { s: acc.s + c }
| captured r |> std/io:print.ln("{{ dep:d }} {{ r.s:d }}")

pub tor levels {}
levels = for(1..5)
    ! each j |> level(dep: @as(i64, @intCast(j * 4)), iters: (@as(usize, 1) << @as(u6, @intCast(20 - j * 4))))

make(depth: 16): kept
|> levels()
|> count(t: kept): ck
|> std/tree:dispose(kept): _
|> std/io:print.ln("{{ ck:d }}")
