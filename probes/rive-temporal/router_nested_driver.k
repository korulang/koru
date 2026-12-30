import std/store
import std/string
import app/nested_vm_sync
import std/io

std/store:new(ids, capacity: 1) { root: 0[i64], old: 0[i64], peer: 0[i64] }

// One row per nonnegative command: main pose, ChildA pose, ChildB pose, ready.
tor tickrow { ms: f64 }
tickrow = app/nested_vm_sync:main.hsm.main-machine(instance: ids.root, ms): p0
    |> app/nested_vm_sync:main-pose-1(instance: ids.root): p1
    |> app/nested_vm_sync:main-pose-2(instance: ids.root): p2
    |> app/nested_vm_sync:main.store.main.ready(instance: ids.root): r
    |> std/io:print.ln("{{ p0:s }} {{ p1:s }} {{ p2:s }} {{ r:any }}")

// -3 replaces the root activation, -4 deliberately uses a dead handle.
// -5 triggers the peer's shared view model, -6 advances just that peer.
tor command { n: i64 }
command = if(n == -3)
    | then |> std/store:stored { ids.old: ids.root }
        |> app/nested_vm_sync:main.take(instance: ids.old)
        |> app/nested_vm_sync:main.create(): fresh
        |> std/store:stored { ids.root: fresh }
    | else |> if(n == -4)
        | then |> app/nested_vm_sync:main.store.main.go(instance: ids.old)
        | else |> if(n == -5)
            | then |> app/nested_vm_sync:main.store.main.go(instance: ids.peer)
            | else |> if(n == -6)
                | then |> app/nested_vm_sync:main.hsm.main-machine(instance: ids.peer, ms: 100.0): q0
                    |> app/nested_vm_sync:main-pose-1(instance: ids.peer): q1
                    |> app/nested_vm_sync:main-pose-2(instance: ids.peer): q2
                    |> app/nested_vm_sync:main.store.main.ready(instance: ids.peer): qr
                    |> std/io:print.ln("peer {{ q0:s }} {{ q1:s }} {{ q2:s }} {{ qr:any }}")
                | else |> ordinary(n)

tor ordinary { n: i64 }
ordinary = if(n == -2)
    | then |> app/nested_vm_sync:main.store.main.go(instance: ids.root)
    | else |> tickrow(ms: @as(f64, @floatFromInt(n)))

app/nested_vm_sync:main.create(): a |> std/store:stored { ids.root: a }
app/nested_vm_sync:main.create(): b |> std/store:stored { ids.peer: b }
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> command(n)
    | err _ |> std/io:print.ln("invalid sample")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")
