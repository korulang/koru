---
type: belief
id: frag-a-raw-catalog-reader-does-not-follow-parts
provenance: 2026-12-18 C catalog regression after a line-wall split; 400_237 failed with zero harvested rows and passed when the rows returned to the root file
ts: 2026-12-18
tags: [koru, catalog, parts, emission]
---

# A raw catalog reader does not follow parts

The ordinary importer merges a module's parts, but the C emission catalog
reader opens and parses the target root file directly. Moving its data rows
to a `~part` left the imported module intact while the catalog reader found
zero rows. The C output then lacked its declared types, includes, helpers and
constructs.

Until the catalog reader consumes the merged module, keep its rows in the
root file. Host-side type declarations can live in a part because that
reader does not need them. A line-wall split must be checked against every
consumer of the source, including readers that bypass the import pipeline.

The remaining design question is whether the catalog should use the merged
module directly. Doing so would give imports and the emitter the same source
of declared policy; it needs a test that fails when rows move to a part.
