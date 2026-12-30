// Temporal programming. Read docs/temporal.md for the shared examples,
// implementation order and evidence needed to turn each decision into work.
// This part belongs to the repo manifest. Importing std/time stays unchanged.

// First decision for the next implementation. See the sample table in
// docs/temporal.md. The public vocabulary uses scalars and Tor outputs.
~std/todo:doubted {
    "name": "temporal-easing",
    "question": "Should named easing curves live in std/easing or alongside the pure scalar verbs in std/signal? Sample a 50 ms ramp out of order, vary its peak at fixed time, then reverse from the sampled value. Compare the generated arithmetic with a handwritten expression.",
    "evicts": "A separate easing module if the same stateless curves can be reused and specialized through signal without requiring filter history.",
    "tags": ["temporal", "easing", "signal"]
}

// Clock arithmetic and demand. 685_001 and 685_002 cover the current baseline.
~std/todo:doubted {
    "name": "temporal-clock-domains",
    "question": "Where should a declaration check clock identity when the runtime values are scalar nanoseconds? Try two independent transports at the same frequency and a wall timestamp used as a monotonic origin.",
    "evicts": "Per-binding clock metadata if explicit conversion at transport boundaries catches the same mistakes.",
    "tags": ["temporal", "time", "proto"]
}

~std/todo:doubted {
    "name": "temporal-frequency-roles",
    "question": "Should sample rate, cyclic frequency and refill rate carry distinct roles in addition to dimensions? Try swapping a filter's sample rate and cutoff and feeding tokens per second to a phase accumulator.",
    "evicts": "Dedicated nominal types for roles that ordinary quantity and parameter checks can distinguish.",
    "tags": ["temporal", "frequency", "quantity", "signal"]
}

~std/todo:doubted {
    "name": "temporal-rate-conversion",
    "question": "685_001 covers exact phase and carry. When two consumers share a source but skip different ticks, should each derive its boundary from an origin or maintain its own remainder? Compare both under rate changes.",
    "evicts": "Shared conversion state when a direct calculation from the origin preserves every boundary.",
    "tags": ["temporal", "frequency", "realization"]
}

~std/todo:doubted {
    "name": "temporal-demand-evaluation",
    "question": "685_001 covers fixed refill on request. Should a rate change settle credit immediately, and should a listener with no arriving request own a scheduled deadline?",
    "evicts": "Lazy catch-up on paths where it would skip an observable crossing or lose rate history.",
    "tags": ["temporal", "time", "store", "signal"]
}

// 2. Tracks and ordinary code distributed across time.
~std/todo:doubted {
    "name": "temporal-proto-tracks",
    "question": "Should a timeline derive a subset of typed writable paths from a Proto? Check nominally distinct fields, nested paths, sparse keys, refinements and a Boolean given linear interpolation.",
    "evicts": "Implicit path derivation where targets require an explicit binding or interpolation law.",
    "tags": ["temporal", "timeline", "proto"]
}

~std/todo:doubted {
    "name": "temporal-tracker-source",
    "question": "Can a library Source block lower aligned tracker rows to ordinary typed tracks and flow calls with per-cell diagnostics and stable Omni selection after a format round trip?",
    "evicts": "Tracker-specific parser syntax if the standard transform and printer suffice.",
    "tags": ["temporal", "timeline", "language", "omni"]
}

~std/todo:doubted {
    "name": "temporal-marker-delivery",
    "question": "Should sampling and seeking be effect-free by default, with a separate traversal delivering markers? Decide exact endpoints, simultaneous actions, wrap, reverse and cancellation during delivery.",
    "evicts": "An implicit event cursor on every sampled timeline if traversal alone owns delivery.",
    "tags": ["temporal", "timeline", "effects"]
}

// This existing fixture fails before the effect runs. The opposite direction,
// handling an effect inside a watch, needs a separate Koru regression.
~std/todo:owed {
    "name": "temporal-restore-pulse-store-witness",
    "site": "tests/regression/600_STDLIB/690_STORE/690_332_store_write_inside_custom_effect_arm/input.kz",
    "owed": "Restore the parked custom pulse to store regression. Its embedded source omits the tilde on the store declaration. Keep all five writes and require sum 30 at done before retiring the stale marker.",
    "witness": "690_332_store_write_inside_custom_effect_arm",
    "tags": ["temporal", "regression", "effects", "store"]
}

// 3. Activation, lifetime and scheduling.
~std/todo:doubted {
    "name": "temporal-instance-custody",
    "question": "Can state entry own a local playback offset while an overlapping spawn issues an independent obligation? Exercise restart, interruption, row relocation, removal and reuse without transferring an old completion to a new entity.",
    "evicts": "A mandatory allocated playback object for each activation if lifetime follows the state or row.",
    "tags": ["temporal", "hsm", "store", "custody"]
}

~std/todo:doubted {
    "name": "temporal-settlement",
    "question": "Should repeated decisions within one advance be a general HSM policy? Compare action writes visible to the next guard with the existing parallel-phase replay, including zero elapsed time and cycle diagnostics.",
    "evicts": "A universal repeat-until-stable rule if distinct behaviors need explicit settlement policies.",
    "tags": ["temporal", "hsm", "store"]
}

~std/todo:doubted {
    "name": "temporal-fused-reactions",
    "question": "Can a stripe fuse sampling, a store write and a threshold crossing while preserving callback order? Compare two writers, an intervening heal and an observer that changes the next guard.",
    "evicts": "Fusion or precomputed crossing times where ordered reactions can change the result.",
    "tags": ["temporal", "store", "stripe", "realization"]
}

~std/todo:doubted {
    "name": "temporal-multirate-scheduling",
    "question": "Can existing parallel and kernel machinery derive a safe schedule from rates, lifetimes and transitive effects? Include dynamic aliases, joins, same-time actions and the cost of dispatch.",
    "evicts": "Automatic parallel execution where disjointness, ordering or a performance benefit cannot be established.",
    "tags": ["temporal", "parallel", "realization"]
}

// 4. Multiple authors and consumers of the same program.
~std/todo:doubted {
    "name": "temporal-source-projection",
    "question": "Can tracker source, Omni and mapped external data share a typed representation that can be printed, edited and read back without losing sparse keys, units, curves, action order or provenance?",
    "evicts": "A separate editor project format if the program and its projections carry all required information.",
    "tags": ["temporal", "omni", "import"]
}

~std/todo:doubted {
    "name": "temporal-named-asset-exports",
    "question": "Can an ordinary imported transform expose file-scoped stores, machines and timelines in time for static name resolution? Compile one machine alone and then bind that same declaration into a scene.",
    "evicts": "A privileged asset loader and a separate renderer-owned behavior evaluator if ordinary declarations compose.",
    "tags": ["temporal", "modules", "realization", "rive"]
}
