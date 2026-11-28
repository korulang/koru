// TEST: std/ontology — rows harvest into ontology_table.txt at compile time.
//
// Pins the harvest half of rung one: `describes` rows for entities (bare
// target) and edges (`a -> b` target) land in the compile-cwd table,
// upserted by canonical key, one line per row, kind and body intact.
// post.sh verifies the table rows byte-for-byte.

import std/io
import std/ontology

tor search-customers { query: string } -> string

pub tor book-flight { customer: string, flight: string }
| ok
| error

search-customers = cond(query)
| c _ -> "c-118"
book-flight = cond(customer)
| c _ -> "conf-9921"

std/ontology:vocabulary {
    "kinds": ["use-case", "external-system"],
    "relations": ["calls"]
}

std/ontology:describes(booking-api) {
    "kind": "external-system",
    "declared": "2026-11-28",
    "text": "Upstream REST API. Tokens expire after 20 minutes."
}

std/ontology:describes(search-customers) {
    "kind": "use-case",
    "text": "Customer search. Read-only; safe to retry, safe to cache."
}

std/ontology:describes(search-customers => booking-api) {
    "kind": "calls",
    "text": "REST over OAuth2, client-credentials flow."
}

std/ontology:describes(book-flight -> error) {
    "kind": "calls",
    "text": "Failure path: payment declined or upstream timeout — retry once."
}

std/io:print.ln("compiled")
