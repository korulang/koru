// TEST: std/kernel — `koruc explain` reports the layout/iteration strategy
// each kernel:init actually emits, plus the per-op field-access profile a
// chooser would analyze. Layout follows the init FORM, not analysis: a
// literal dataset is AoS serial; a std/store:new-backed init is SoA
// columns with adaptive parallel for `self` only (pairwise/scan serial,
// reduce and variants refused there).

import std/kernel
import std/store
import std/io

std/kernel:shape(Body) {
    x: f64,
    y: f64,
    mass: f64,
}

std/kernel:init(Body) {
    { x: 0.0, y: 0.0, mass: 1.0 },
    { x: 1.0, y: 0.0, mass: 2.0 },
}
| kernel k |> std/kernel:self { k.mass *= 1.0 }
| computed c |> std/io:print.blk { len={{ c.len:d }} }

std/store:new(world, capacity: 8) { x: f64, vx: f64, mass: f64 }

std/kernel:init(world) {}
| kernel k |> std/kernel:step(0..1)
    | step |> std/kernel:pairwise {
            const dx = k.x - k.other.x;
            k.vx += dx * k.other.mass;
            k.other.vx += dx * k.mass;
        } |> std/kernel:self {
                k.x += k.vx;
            }
