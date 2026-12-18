// Import this directory as "native". The application chooses which bodies run.
import std/target
import std/deps

std/target:target(odin) { "emitter": "emit-object", "command": ["python3", "./../odin_object.py", "./../pixel.odin"] }
std/deps:requires.system {
    "name": "odin", "variant": "odin",
    "check": "set -f; IFS=; ${ODIN:-odin} version"
}

std/target:target(bend) { "emitter": "emit-object", "command": ["python3", "./../providers.py", "bend"] }
std/deps:requires.system {
    "name": "bend", "variant": "bend",
    "check": "set -f; IFS=; ${BEND:-bend} --version"
}
