# Choosing storage per allocation

Use `std/mem:alloc` for ordinary storage and `std/mem:alloc.cached` for
frequently reused small blocks. Both return zeroed bytes on success.
They can coexist in one program without a compiler flag.

| Allocation | Success state | Matching cleanup |
| --- | --- | --- |
| `alloc` or `alloc.aligned` | `*Block<owned!>` | `free` |
| `alloc.cached` | `*Block<cached!>` | `free.cached` |

`read`, `write` and `len` borrow `*Block<owned|cached>`. The caller keeps
its original obligation. In a flow with automatic discharge, the compiler
inserts the matching cleanup when a live block leaves scope. In a strict
flow, discharge the obligation explicitly or transfer it.

```koru
import std/io
import std/mem

std/mem:alloc.cached(size: 16)
| ok c
    |> std/mem:write(block: c, index: 0, value: 77)
    |> std/mem:read(block: c, index: 0): w
    |> std/mem:len(block: c): m
    |> std/io:print.ln("{{ m:d }} {{ w:d }}")
| err e |> std/io:print.ln("{{ e:s }}")
```

## When the cache can help

Reuse works best when blocks of the same size are released and allocated
again frequently. Large batches can cost more in misses than reuse saves.
Only the cached allocator looks in the thread's bins. It uses ordinary
storage on a miss, for ineligible requests, and on unsupported targets.
The cleanup obligation stays `cached` in every case.

In 64-bit macOS and Linux ReleaseFast executables linked with libc, each
thread has a 576 KiB payload budget shared across exact allocation sizes
from 8 through 64 bytes in steps of 8. A busy bin may borrow unused space.
When another bin needs room for its first 2,048 blocks, the cache evicts
blocks from bins above 2,048. Sizes include the existing block header
and padding. On a target with a 16-byte header a 16-byte payload uses the
32-byte bin. Debug builds and leak reporting bypass reuse.

The thread releasing a block can reuse it even if a different thread
allocated it. A pthread destructor drains the bins on worker exit.
Allocator overhead is additional.

Run `./run_regression.sh 683_006` to check both borrow states, implicit
cleanup, mismatched frees, reuse, alignment, growth and Wasm compilation.
