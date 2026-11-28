// TEST: std/ontology — an unattested row bootstrap-refuses with the stamp.
//
// Pins rung three's bootstrap: "attest": "" on a row targeting a program
// tor computes the behavioral-surface hash and refuses, teaching the
// correct stamp plus the judgment demand. Paste it and the row compiles.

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

std/ontology:describes(book-flight) {
    "kind": "use-case",
    "attest": "",
    "text": "Booking flow — claim needs attestation."
}
