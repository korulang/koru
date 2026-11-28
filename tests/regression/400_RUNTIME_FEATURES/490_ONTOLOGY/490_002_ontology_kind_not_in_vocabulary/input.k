// TEST: std/ontology — a kind outside the declared vocabulary refuses.
//
// Pins the closed-world half of rung one: "extrenal-system" is not in the
// program's kinds list, so the row is a compile-time KORU214 refusal with
// teaching — never a silent second species fragmenting the graph.

import std/io
import std/ontology

tor search-customers { query: string } -> string

search-customers = cond(query)
| c _ -> "c-118"

std/ontology:vocabulary {
    "kinds": ["use-case", "external-system"],
    "relations": ["calls"]
}

std/ontology:describes(booking-api) {
    "kind": "extrenal-system",
    "text": "Typo — must refuse."
}
