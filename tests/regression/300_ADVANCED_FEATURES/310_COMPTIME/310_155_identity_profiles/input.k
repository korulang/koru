// A program can introduce itself without changing what it prints.
import std/io
import std/identity

std/identity:profile {
    "name": "Night Owl",
    "about": "I find the last train home. Tell me where you're starting.",
    "looking-for": "A station and a departure time",
    "website": "https://example.org/night-owl",
    "accent": "#5846AB"
}

std/io:print.ln("23:42")
