#!/bin/bash
# Pin (CONTROL): mutual recursion must NOT be transformed — neither tor is
# direct self-recursion. Baseline census measured on the current lowering
# (tail-mutual flattens: is_even=1 is_odd=0 handler sites — the parity chain
# runs as loops inside the handler_impls, only the external is-even call
# remains). The pin asserts those counts are UNCHANGED and no
# parameter-substituted guards appear.
set -e
esites=$(grep -o 'is_even_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
osites=$(grep -o 'is_odd_event\.handler(' output_emitted.zig | wc -l | tr -d ' ')
if [ "$esites" -ne 1 ] || [ "$osites" -ne 0 ]; then
    echo "FAIL: mutual handler census changed (is_even=$esites is_odd=$osites, baseline 1/0) — mutual recursion was transformed"
    exit 1
fi
if grep -qE 'n - 1\)?.*== 0|\(n - 1\) == 0' output_emitted.zig; then
    echo "FAIL: parameter-substituted guard present — mutual recursion was unrolled"
    exit 1
fi

# Direct calls above stay intact. A sum over a bounded remainder can
# instead count the alternating results, restarting at each period.
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
python3 - "$root/input.k" <<'PY'
from pathlib import Path
import sys
decl = Path(sys.argv[1]).read_text().split('is-even(n: 10)')[0]
program = [decl]
expected = []
for period in (1, 2, 7, 12):
    for lo, hi in [(0, 1), (1, 33), (13, 55), (4294967277, 4294967295)]:
        for name, parity in [('is-even',0), ('is-odd',1)]:
            total = sum(i % period % 2 == parity for i in range(lo,hi))
            seed = 2**63-1-total if lo == 13 else -4
            program.append(f'''
capture {{ count: {seed}[i64] }}
! as state |> for({lo}..{hi})
    ! each j |> {name}(n: @rem(@as(i64, @intCast(j)), {period})): bit |> captured {{ count: state.count + bit }}
| captured out |> std/io:print.ln("{{{{ out.count:d }}}}")''')
            expected.append(str(seed+total))
Path('input.k').write_text('\n'.join(program))
Path('expected').write_text('\n'.join(expected)+'\n')
PY
build() {
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
}
build
./output >actual
diff -u expected actual
test "$(grep -c 'const __koru_alternating_sum:' output_emitted.zig)" = 32

KORU_COLLAPSE_OFF=1 "$root/backend" output
./output >actual
diff -u expected actual
if grep -q '__koru_alternating_sum' output_emitted.zig; then exit 1; fi

# Changing either edge, the base condition, or the returned value
# invalidates the proof. Use small seeds for the changed recurrences.
cp input.k positive.k
for change in 's/then -> 0/then -> 1/' 's/is-even(n: n - 1)/is-odd(n: n - 1)/' 's/n == 0/n < 2/' 's/ -> v$/ -> v + 1/' 's/state.count + bit/state.count - bit/'; do
    sed -e 's/count: [0-9]*\[i64\]/count: 0[i64]/' -e "$change" positive.k >input.k
    build
    if grep -q '__koru_alternating_sum' output_emitted.zig; then exit 1; fi
    ./output >actual
    KORU_COLLAPSE_OFF=1 "$root/backend" output
    ./output >expected
    diff -u expected actual
done

# Either stable branch can be selected once. Testing the running count
# instead switches after the first term and must stay inside the loop.
sed '/^is-even(n: 10)/,$d' "$root/input.k" >input.k
for guard in 'state.mode < 2' 'state.mode < 1' 'state.count < 1'; do
    cat >>input.k <<KORU
capture { count: 0[i64], mode: 1[i64] }
! as state |> for(1..33)
    ! each j |> if($guard)
        | then |> is-odd(n: @rem(@as(i64, @intCast(j)), 7)): bit |> captured { count: state.count + bit }
        | else |> is-even(n: @rem(@as(i64, @intCast(j)), 2)): other |> captured { count: state.count + other }
| captured out |> std/io:print.ln("{{ out.count:d }}")
KORU
done
build
test "$(grep -c 'const __koru_selected_sum:' output_emitted.zig)" = 2
printf '%s\n' 14 16 17 >expected
./output >actual
diff -u expected actual
