// Ordinary timed code without a property target or playback object.
import std/io
import std/tracker

tor initialize {}
initialize = std/io:print.ln("initialize")

tor connect { at: u64 }
connect = std/io:print.ln("connect {{ at:d }}")

tor announce {}
announce = std/io:print.ln("announce")

std/tracker(startup) {
    ms    actions
     0    initialize
    50    connect, announce
}

startup-enter()
    |> startup-advance(prev: 0, curr: 49)
    |> std/io:print.ln("before")
    |> startup-advance(prev: 49, curr: 51)
    |> startup-advance(prev: 51, curr: 51)
    |> startup-advance(prev: 51, curr: 0)

std/io:print.ln("immediate")
startup-run()
