# 620_024 — the scoped return declaration is not a lifetime extension

`fmt:ln`'s `.text` is a `scratch@scoped` borrow: it lives in the frame that
formatted. `-> string<*@scoped>` only declares that the caller's binding
stays scoped. It does not let the callee hand out a borrow into its own
frame — `render` formats and returns `l.text`, so the produce edge must
refuse it (KORU030).

The legal exits are copy-out (620_012) and forwarding a borrow the caller
supplied (620_014).
