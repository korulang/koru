# 620_026 — one local branch is enough to refuse a scoped output

`pick` returns the caller's scoped `data` on one arm and returns a fresh
`fmt:ln` result on the other. A declaration that can forward a caller's
borrow is not a licence for every arm: one arm hands the callee's frame
out, so the program must refuse.
