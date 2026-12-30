// A marker cannot silently discard required outcomes.
import std/tracker
import std/proto

std/proto(Lamp) {
    on: bool
}

tor acquire {}
| opened
| denied
proc acquire|zig { return .opened; }

std/tracker(startup, on: Lamp) {
    ms    on step    actions
     0    true       acquire
}

startup-enter()
