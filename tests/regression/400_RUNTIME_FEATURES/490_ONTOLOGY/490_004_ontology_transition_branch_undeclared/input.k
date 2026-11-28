// TEST: std/ontology — a transition row naming an outcome the tor does not
// declare refuses at compile time.
//
// Pins the branch half of rung-two verification: `book-flight -> timeout`
// is verified against the tor's declared branch set (`ok`, `error`) —
// `timeout` is not a member, so the row is a KORU214 refusal with teaching.
// Rename a branch in the program and every row naming it breaks the build;
// that is the anti-rot contract.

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

std/ontology:describes(book-flight -> timeout) {
    "kind": "calls",
    "text": "Names an outcome the tor never declares — must refuse."
}
