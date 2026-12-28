# 620_031 — a slice of a scoped borrow is still scoped

`l.text[0..3]` is a slice of the same frame-bound scratch, not a new
string. The produce wall must look through the slice expression instead
of accepting only a plain dotted path.
