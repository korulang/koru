#!/bin/bash
set -eu
test "$(printf 'ab,,cd,e\n' | ./output)" = "6 1"
grep -q '__koru_segment' output_emitted.zig
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# Check both values for every possible last separator near vector
# boundaries, plus empty records, no delimiter, and mixed byte strings.
cat >check.py <<'PY'
import random, subprocess, sys
exe, delim, initial, step, total, reset = sys.argv[1:]
initial, step, total, reset = map(int, (initial, step, total, reset))
d = delim.encode()
lines = [b'', d, d*257, b'a'*4097, d+b'x'*4097, b'a'*4097+d]
for length in (15,16,17,31,32,33,47,48,49,63,64,65,129):
    lines += [b'a'*i+d+b'b'*(length-1-i) for i in range(length)]
rng = random.Random(129)
lines += [bytes(rng.choice([0, 65, 255, d[0], d[0]]) for _ in range(n)) for n in range(300)]
expected = []
for line in lines:
    a, b = total, initial
    for ch in line:
        if ch == d[0]:
            a, b = a+b, reset
        else:
            b += step
    expected.append(f'{a} {b}')
actual = subprocess.check_output([exe], input=b'\n'.join(lines)+b'\n').decode().splitlines()
assert actual == expected, next(((i,x,y) for i,(x,y) in enumerate(zip(expected,actual)) if x!=y), (len(actual),len(expected)))
PY
python3 check.py "$root/output" , 7 1 -5 0
build() {
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
}
# Reverse the condition and update order, use another step and delimiter.
sed -e "s/ch == ','/ch != ':'/" \
    -e 's/then |> captured { total: a.total + a.run, run: 0 }/then |> captured { run: a.run + 3 }/' \
    -e 's/else |> captured { run: a.run + 1 }/else |> captured { run: 0, total: a.total + a.run }/' "$root/input.k" >input.k
build
grep -q '__koru_segment' output_emitted.zig
python3 check.py ./output : 7 3 -5 0

# Resetting to one makes every delimiter observable.
sed 's/run: 0 }/run: 1 }/' "$root/input.k" >input.k
build
if grep -q '__koru_segment' output_emitted.zig; then exit 1; fi
python3 check.py ./output , 7 1 -5 1

# Near maxInt, the worst-case bound refuses, yet this path fits exactly.
sed 's/-5\[i64\]/9223372036854775800[i64]/' "$root/input.k" >input.k
build
grep -q '__koru_segment' output_emitted.zig
test "$(printf ',%040d\n' 0 | ./output)" = '9223372036854775807 40'
