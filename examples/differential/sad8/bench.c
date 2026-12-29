// All kernels use the same call site, ABI, input order and hot data.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef uint32_t kernel(uint64_t, uint64_t);
extern kernel koru_zig_sad8, koru_simd_sad8, replay, patched, koru_mlir_sad8, koru_llvm_sad8;
static kernel *const fn[] = {koru_zig_sad8, koru_simd_sad8, replay, patched, koru_mlir_sad8, koru_llvm_sad8};
static const char *names[] = {"zig", "zig_simd", "replay", "patched", "mlir", "llvm"};
enum { N = 1024, K = sizeof(fn) / sizeof(fn[0]), REPS = 1024 };
static uint64_t a[N], b[N];

static uint64_t next(void) {
    static uint64_t state = 1337;
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    return state;
}

static uint32_t reference(uint64_t x, uint64_t y) {
    uint32_t total = 0;
    for (int i = 0; i < 8; ++i, x >>= 8, y >>= 8)
        total += abs((int)(x & 255) - (int)(y & 255));
    return total;
}

__attribute__((noinline)) static uint64_t run(kernel *f) {
    uint64_t sum = 0;
    for (int r = 0; r < REPS; ++r)
        for (int i = 0; i < N; ++i) sum += f(a[i], b[i]);
    return sum;
}

int main(void) {
    uint64_t expected = 0;
    for (int i = 0; i < 131072; ++i) {
        uint64_t x = i < 65536 ? (i & 255) * UINT64_C(0x0101010101010101) : next();
        uint64_t y = i < 65536 ? (i >> 8) * UINT64_C(0x0101010101010101) : next();
        uint32_t want = reference(x, y);
        for (int j = 0; j < K; ++j) {
            uint32_t got = fn[j](x, y);
            if (got != want) {
                fprintf(stderr, "%s pair %d expected %u got %u\n", names[j], i, want, got);
                return 1;
            }
        }
        a[i % N] = x;
        b[i % N] = y;
    }
    for (int i = 0; i < N; ++i) expected += reference(a[i], b[i]);
    puts("round,kernel,ns_per_call");
    for (int r = -1; r < 3 * K; ++r) {
        for (int j = 0; j < K; ++j) {
            int k = (j + r + K) % K;
            uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
            uint64_t sum = run(fn[k]);
            uint64_t elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start;
            if (sum != expected * REPS) return 2;
            if (r >= 0) printf("%d,%s,%.6f\n", r, names[k], (double)elapsed / (N * REPS));
        }
    }
}
