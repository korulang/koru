// A track column must name a real path on the Proto it samples. `bogus`
// is not a field of Character, so the refusal lands on the header cell
// that spells it — not on the whole declaration.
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
    ms    bogus.x linear    opacity linear
      0                 1                 0
    200                 2                 1
}
