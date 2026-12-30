// `linear` interpolates between numeric keys; a Boolean leaf has nothing
// to interpolate toward, so the mode token itself is refused — `step`
// holds the discrete value instead.
import std/proto
import std/tracker

std/proto:f64(Opacity)

std/proto(Position) {
    x: f64
    y: f64
}

std/proto(Character) {
    pos: Position
    opacity: Opacity
    visible: bool
}

std/tracker(entrance, on: Character) {
    ms    opacity linear    visible linear
      0                 0    true
    200                 1    false
}
