// TEST: std/ontology — describes without any vocabulary block refuses.
//
// Pins the teaching refusal for the missing declaration: closed-world is
// the point, so rows cannot speak before the program declares what they
// may say.

import std/io
import std/ontology

tor search-customers { query: string } -> string

search-customers = cond(query)
| c _ -> "c-118"

std/ontology:describes(search-customers) {
    "kind": "use-case",
    "text": "No vocabulary anywhere — must refuse."
}
