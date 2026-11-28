// TEST: std/ontology — a stale attestation refuses with both texts.
//
// Pins rung three's drift fire: the stamp no longer matches the tor's
// behavioral surface, so the refusal demands a stated judgment — does the
// claim still hold — before the new stamp may be pasted. Mechanical
// refresh is the failure mode the teaching exists to prevent.

import std/io
import std/ontology

pub tor book-flight { customer: string, flight: string }
| ok
| error
| timeout

book-flight = cond(customer)
| c _ -> ok

std/ontology:vocabulary {
    "kinds": ["use-case", "external-system"],
    "relations": ["calls"]
}

std/ontology:describes(book-flight) {
    "kind": "use-case",
    "attest": "aaaaaa",
    "text": "Booking flow — stamped before the timeout branch existed."
}
