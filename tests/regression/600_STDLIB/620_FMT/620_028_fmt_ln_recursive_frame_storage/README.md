# 620_028 — each active fmt:ln invocation owns its storage

Two call sites (the generic `bufPrint` path and the byte-only path) are
live across a recursive call. Each active invocation has its own frame,
so each site's buffer belongs to that frame. A threadlocal buffer is one
per thread: the recursive entry overwrites all three outer renders.

Expected: entry lines 3, 2, 1, then exit lines 1, 2, 3.
