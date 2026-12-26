// PIN: an if-rooted mutual-tail group whose only inter-member edges are
// dead-result hops (`m(args): _ -> 0`) must still fuse. `|then -> 0` arm
// produces surface as leaf `.expression` nodes — before the fix they flipped
// `bad` in scanMemberReturnLits, const_value stayed null, every dead hop
// refused to lower, and the group switch emitted with zero `continue`s —
// Zig rejects the unused `__koru_self_loop` label (compile failure). With
// const_value = "0" both hops fuse to reassign+continue; da(3) walks
// da→db→da→db→da→db→da(0) and prints 0.
import std/io

pub tor da { i: i64 } -> i64
da = if(i <= 0)
| then -> 0
| else
    |> db(i): _ -> 0

pub tor db { i: i64 } -> i64
db = if(i <= 0)
| then -> 0
| else
    |> da(i: i - 1): _ -> 0

da(i: 3): r |> std/io:print.ln("{{ r:d }}")
