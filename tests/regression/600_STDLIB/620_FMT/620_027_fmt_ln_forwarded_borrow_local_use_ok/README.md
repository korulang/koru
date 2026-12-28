# 620_027 — local formatting does not poison a forwarded borrow

`keep` formats a line in its own frame (consumed by print) and returns
`data`, the scoped borrow its caller supplied. The local scratch dies at
return; `data` belongs to the caller's frame. The scoped-output declaration
is a legal forward here, and local use must not refuse it.
