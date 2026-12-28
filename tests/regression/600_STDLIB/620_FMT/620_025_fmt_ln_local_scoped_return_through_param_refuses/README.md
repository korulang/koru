# 620_025 — a scoped param cannot launder a local borrow back out

`pass` takes `string<*@scoped>` and returns it — legal forwarding for a
borrow the caller supplied (620_014). But `render` feeds it `l.text` from
its own frame, then returns the result through its declared
`-> string<*@scoped>`. Provenance is still local after crossing the
declared-scoped param, so the produce edge must refuse `-> d`.
