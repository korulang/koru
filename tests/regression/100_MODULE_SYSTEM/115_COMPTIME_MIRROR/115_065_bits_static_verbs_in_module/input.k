// MIRROR of 698_020_bits_static_verbs: the static bitvector declaration and
// its set/flip/test verbs relocated into an imported module. This pins
// bits:new, bits:set, bits:flip and bits:test where the emitted bitvector type
// and instance must qualify through the module boundary.
import app/lib

app/lib:run()
