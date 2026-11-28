// TEST: std/ontology — a transition row naming a tor that does not exist
// refuses at compile time.
//
// Pins the tor half of rung-two verification: transition rows are verified
// against the program itself, so renaming or deleting the tor breaks every
// row that names it. This is what no external documentation system can do.

import std/io
import std/ontology

pub tor book-flight { customer: string, flight: string }
| ok
| error

book-flight = cond(customer)
| c _ -> ok

std/ontology:vocabulary {
    "kinds": ["use-case", "external-system"],
    "relations": ["calls"]
}

std/ontology:describes(cancel-flight -> error) {
    "kind": "calls",
    "text": "cancel-flight does not exist anywhere — must refuse."
}
