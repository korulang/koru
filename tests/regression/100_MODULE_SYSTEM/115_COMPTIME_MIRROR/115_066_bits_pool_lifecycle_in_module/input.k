// MIRROR of 698_021_bits_pool_lifecycle: the runtime-extent bitvector pool,
// alloc, verbs and free relocated into an imported module. This pins
// bits:pool, bits:alloc and bits:free across the boundary while really
// exercising set/flip/test on the allocated lanes.
import app/lib

app/lib:run()
