import std/target
import std/deps

std/target:target(native) { "emitter": "emit-object", "command": ["python3", "./native.py"] }
std/deps:requires.system {
    "variant": "native",
    "name": "native-rust",
    "check": "rustc --version",
    "brew": "rust"
}
std/target:target(idle) { "emitter": "emit-object", "command": ["no-such-compiler"] }
std/deps:requires.system { "variant": "idle", "name": "idle-compiler", "check": "no-such-compiler" }
