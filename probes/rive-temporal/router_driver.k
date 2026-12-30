import std/store
import std/string
import app/state_action_vm_sync
import std/io

std/store:new(ids, capacity: 1) { left: 0[i64], right: 0[i64], old: 0[i64], peer: 0[i64] }
tor tick { ms: f64 }
tick = app/state_action_vm_sync:state-enter.hsm.state-machine-1(instance: ids.left, ms): a
    |> app/state_action_vm_sync:state-enter.store.main.ready(instance: ids.left): ar
    |> app/state_action_vm_sync:transition-end.hsm.state-machine-1(instance: ids.right, ms): b
    |> app/state_action_vm_sync:transition-end.store.main.ready(instance: ids.right): br
    |> std/io:print.ln("{{ a:s }} {{ ar:any }} {{ b:s }} {{ br:any }}")

app/state_action_vm_sync:state-enter.create(): a |> std/store:stored { ids.left: a }
app/state_action_vm_sync:transition-end.create(): b |> std/store:stored { ids.right: b }
app/state_action_vm_sync:transition-end.create(): c |> std/store:stored { ids.peer: c }
std/io:read-lines()
! line l |> std/string:parse-int(s: l)
    | ok n |> command(n)
    | err _ |> std/io:print.ln("invalid sample")
| done _ |> _
| failed _ |> std/io:print.ln("read failed")

// -3 replaces the timed activation, -4 deliberately uses a dead handle.
// -5 triggers the peer, -6 advances just that peer.
tor command { n: i64 }
command = if(n == -3)
    | then |> std/store:stored { ids.old: ids.right }
        |> app/state_action_vm_sync:transition-end.take(instance: ids.old)
        |> app/state_action_vm_sync:transition-end.create(): fresh
        |> std/store:stored { ids.right: fresh }
    | else |> if(n == -4)
        | then |> app/state_action_vm_sync:transition-end.store.main.go(instance: ids.old)
        | else |> if(n == -5)
            | then |> app/state_action_vm_sync:transition-end.store.main.go(instance: ids.peer)
            | else |> if(n == -6)
                | then |> app/state_action_vm_sync:transition-end.hsm.state-machine-1(instance: ids.peer, ms: 100.0): pose
                    |> app/state_action_vm_sync:transition-end.store.main.ready(instance: ids.peer): bit
                    |> std/io:print.ln("{{ pose:s }} {{ bit:any }}")
                | else |> ordinary(n)

tor ordinary { n: i64 }
ordinary = if(n == -1)
    | then |> app/state_action_vm_sync:state-enter.store.main.go(instance: ids.left)
    | else |> if(n == -2)
        | then |> app/state_action_vm_sync:transition-end.store.main.go(instance: ids.right)
        | else |> tick(ms: @as(f64, @floatFromInt(n)))
