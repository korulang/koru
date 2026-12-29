// Open decisions for koru_std/optimizer.k. For implemented rules, follow
// koru_std/optimizations/loops.kz and the cases in 270_OPTIMIZATIONS.
// Bacon, Graham & Sharp, Compiler Transformations for High-Performance Computing
// https://pages.cs.wisc.edu/~fischer/cs701.f07/surveys.Dec94.pdf
//
// Compare emitted code and time against the same
// program left to Zig. Promote a decision to owed with a failing witness.
// Keep explanations beside the rule, as in optimizations/loops.sums.kz.

// §6.2.6. Compare against the best untiled order on cache-sized and
// larger grids. Check ragged edges with dimensions one past a tile.
std/todo:doubted {
    "name": "tile-grid-loops-for-reuse",
    "question": "Should Koru tile independent grid nests with repeated reads when loop order alone leaves poor cache reuse?",
    "evicts": "Compiler-selected tile sizes and partial-tile handling for these nests.",
    "tags": ["ruling", "optimizer", "grid"]
}

// std/grid:sweep already consumes [order(...)] in grid.sweep.kz (697_038).
// Measure the projected store columns, not capacity times the whole row.
// Probe one i64 column with r.v: r.v + 1. Vary live data from 32 KiB
// through 144, 192 and 256 KiB to 8 MiB at fixed capacity. Time paired
// forward and alternating sweeps in both trial orders. Verify every row
// after each trial. Repeat with multiple projected columns before deciding.
// Check visit traces, guards, dense [ordinal] values and independent sites.
std/todo:doubted {
    "name": "store-query-traversal-order",
    "question": "Should std/store:query consume [order(reverse)] and [order(alternating)] for dense scans with stable membership? Keep forward as the default and choose direction once per invocation.",
    "evicts": "Opt-in traversal order for repeated dense column scans in store.query.kz.",
    "tags": ["ruling", "optimizer", "store"]
}

// store.query.kz dispatches these separately. A take can swap the last
// live row into the cursor. An indexed first selects the lowest live row.
std/todo:doubted {
    "name": "store-query-order-boundaries",
    "question": "Which ordered queries must std/store refuse? Check first, indexed buckets, views and bodies reaching take or insert against exact row traces, including swap removal and changes in live length.",
    "evicts": "Extending explicit order beyond stable dense scans without silently ignoring it or skipping or repeating rows.",
    "tags": ["ruling", "optimizer", "store"]
}
