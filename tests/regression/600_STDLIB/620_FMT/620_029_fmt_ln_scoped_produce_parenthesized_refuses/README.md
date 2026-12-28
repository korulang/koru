# 620_029 — parenthesized scoped produce refuses

`-> (l.text)` is the same scoped borrow as `-> l.text` (620_011). The
produce wall must look through the parentheses instead of accepting only
exact dotted-path spelling.
