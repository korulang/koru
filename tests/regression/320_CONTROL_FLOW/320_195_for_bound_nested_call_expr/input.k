// Pins: a `for` range bound must be a name/simple expr. This case puts an
// `if`-expression inside @intCast in bound position — `if` is a branch
// FLOW (`if | then | else`), not an expression form, so there is no
// ternary to compute a bound with. KORU104 fires "calls are not
// expressions" — accurate family, wrong culprit: no call caused this.
// The taught shape is tor-chaining: bind the count first
// (`cnt-of(p: x): cn |> for(0..cn)`), as sieve_primes does. The pure
// call-in-bound case is pinned alongside at 320_196.
import std/io
for(0..@as(usize, @intCast(if(true) 2 else 0))) ! each i |> std/io:print.ln("{{ i:d }}")
