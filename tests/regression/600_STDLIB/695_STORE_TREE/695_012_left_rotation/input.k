import std/io
import std/store

// The store owns eight slots. Links are handles, with -1 for an absent edge.
[tree]std/store:new(nodes, capacity: 8) { key: i64, red: i64, left: i64, right: i64 }
std/store:new(tree) { root: -1[i64] }

tor link { p: i64, child: i64 }
link = if(p == -1)
| then |> std/store:stored { tree.root: child }
| else |> if(nodes[child].key < nodes[p].key)
    | then |> std/store:stored { nodes[p].left: child }
    | else |> std/store:stored { nodes[p].right: child }

// Match the old edge by identity, independently of the key ordering.
tor replace-child { p: i64, x: i64, y: i64 }
replace-child = if(p == -1)
| then |> std/store:stored { tree.root: y }
| else |> if(nodes[p].left == x)
    | then |> std/store:stored { nodes[p].left: y }
    | else |> std/store:stored { nodes[p].right: y }

tor move-middle { x: i64, middle: i64 }
move-middle = if(middle != -1)
| then |> std/store:stored { nodes[middle].parent: x }

// Snapshot the handles before changing links. Promote y before reparenting
// x so the parent chain stays acyclic throughout the rotation.
tor pivot { x: i64, y: i64, p: i64, middle: i64 }
pivot = std/store:stored { nodes[x].right: middle }
    |> move-middle(x, middle)
    |> std/store:stored { nodes[y].parent: p }
    |> replace-child(p, x, y)
    |> std/store:stored { nodes[y].left: x }
    |> std/store:stored { nodes[x].parent: y }

tor rotate-left { x: i64 }
| rotated i64
| no-right

rotate-left = if(nodes[x].right == -1)
| then => no-right
| else |> pivot(x, y: nodes[x].right, p: nodes[x].parent, middle: nodes[nodes[x].right].left)
    |> => rotated nodes[x].parent

tor dump {}
dump = std/io:print.ln("root {{ tree.root:d }}")
    |> std/store:query(nodes)
        ! query { [row]e, [id]h } |> std/io:print.ln("{{ h:d }} {{ e.key:d }} {{ e.red:d }} {{ e.parent:d }} {{ e.left:d }} {{ e.right:d }}")

tor turn { x: i64 }
turn = rotate-left(x)
| rotated y |> std/io:print.ln("promoted {{ nodes[y].key:d }}")
| no-right |> std/io:print.ln("no-right")

std/store:insert(nodes) { key: 40, red: 0, left: -1, right: -1 }
| row a |> link(p: -1, child: a)
    |> std/store:insert(nodes) { key: 20, red: 0, left: -1, right: -1 }
    | row b |> std/store:stored { nodes[b].parent: a }
        |> link(p: a, child: b)
        |> std/store:insert(nodes) { key: 60, red: 0, left: -1, right: -1 }
        | row c |> std/store:stored { nodes[c].parent: a }
            |> link(p: a, child: c)
            |> std/store:insert(nodes) { key: 10, red: 0, left: -1, right: -1 }
            | row d |> std/store:stored { nodes[d].parent: b }
                |> link(p: b, child: d)
                |> std/store:insert(nodes) { key: 30, red: 0, left: -1, right: -1 }
                | row e |> std/store:stored { nodes[e].parent: b }
                    |> link(p: b, child: e)
                    |> std/store:insert(nodes) { key: 50, red: 0, left: -1, right: -1 }
                    | row f |> std/store:stored { nodes[f].parent: c }
                        |> link(p: c, child: f)
                        |> std/store:insert(nodes) { key: 70, red: 0, left: -1, right: -1 }
                        | row g |> std/store:stored { nodes[g].parent: c }
                            |> link(p: c, child: g)
                            |> std/store:insert(nodes) { key: 80, red: 1, left: -1, right: -1 }
                            | row h |> std/store:stored { nodes[h].parent: g }
                                |> link(p: g, child: h)
                                |> dump()
                                |> turn(x: a)
                                |> dump()
                                |> turn(x: b)
                                |> dump()
                                |> turn(x: g)
                                |> dump()
                                |> turn(x: h)
                                |> dump()

// No node was lost or allocated by a rotation.
std/store:insert(nodes) { key: 90, red: 1, left: -1, right: -1 }
| row _ |> std/io:print.ln("unexpected space")
| full |> std/io:print.ln("full")
