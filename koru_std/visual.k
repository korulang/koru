// RULED: std/visual(my-tor) { ... } uses the default tor for a local declaration.
// std/visual:module { ... } sets the module defaults. Both are [norun].
// The frontend reads glyph, accent, image and branch glyphs in glance.
// Use "branch.glyph" to disambiguate a branch named glyph (likewise accent or image).
// Optional identity metadata for frontend tools. Source blocks contain JSON fields.
// std/visual:module { "glyph": "📁", "accent": "#35E29F", "image": "./files.svg" }
// std/visual(read-file) { "glyph": "📖", "not-found": "∅" }
// A tor overrides individual module fields. Branch keys refer to this tor only.
// Use "effect.reply" to identify a named continuation of an effect.
[norun]pub tor default { expr: Expression, source: Source }
[norun]pub tor module { source: Source }
