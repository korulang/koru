#!/bin/bash
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Check every position independently, including the five-element tail.
check() {
    local seed=$1 size=$2 modulus=$3 vector=$4 i
    ./output >"$work/actual"
    {
        for ((i=0; i<size; i++)); do
            echo $(( ((seed + i) * 7 % modulus) * 7 % modulus % 13 ))
        done
        echo "$seed"
    } >"$work/expected"
    diff -u "$work/expected" "$work/actual"
    if grep -q '__koru_grid_lane' output_emitted.zig; then
        test "$vector" = yes
    else
        test "$vector" = no
    fi
}
check 3 37 101 yes
cd "$work"
variant() {
    local seed=$1 size=$2 modulus=$3 vector=$4
    sed -e "s/3\[i64\]/$seed[i64]/" -e "s/37/$size/g" -e "s/101/$modulus/" "$root/input.k" >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    check "$seed" "$size" "$modulus" "$vector"
}
# Signed inputs and the first seed beyond the product bound use scalar calls.
variant -23 37 101 yes
variant 188232082384791307 37 101 yes
variant 188232082384791308 37 101 yes
variant 3 16 101 yes
variant 3 15 101 no
variant 3 37 2147483649 no

# The same loop at file scope carries its template on the flow itself.
sed -e '/^capture /d' -e 's/^! as state |> //' -e 's/mix(state.seed,/mix(seed: 3,/' \
    -e 's/^  |> for/for/' -e '/^| captured result/c\
std/io:print.ln("3")' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
check 3 37 101 yes

# An induction-dependent seed would produce the wrong stream if hoisted.
sed 's/mix(state.seed,/mix(seed: @as(i64, @intCast(j)),/' "$root/input.k" >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
{
    for ((i=0; i<37; i++)); do echo $((2 * i * 49 % 101 % 13)); done
    echo 3
} >expected
diff -u expected actual
if grep -q '__koru_grid_lane' output_emitted.zig; then exit 1; fi

# Interchange a column-first rectangular fill. Verify every coordinate,
# including the untouched first column. A diagonal recurrence must retain
# column order because (x-1,y+1) has not been written yet in row order.
cat >rectangle.k <<'KORU'
import std/io
import std/grid

std/grid:new(cells, dimensions: 5x9) { value: 0[i64] }

for(1..9)
    ! each x |> for(0..5)
        ! each y |> std/grid:stored { cells[x, y].value: @as(i64, @intCast(x + y * 9)) }

for(0..5)
    ! each y |> for(0..9)
        ! each x |> std/io:print.ln("{{ cells[x, y].value:d }}")
KORU
sed -e 's/each x |> for(0..5)/each x |> for(0..4)/' \
    -e 's/@as(i64, @intCast(x + y \* 9))/1 + cells[x - 1, y + 1].value/' rectangle.k >diagonal.k
for fixture in rectangle diagonal; do
    cp "$fixture.k" input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    ./output >actual
    python3 - "$fixture" <<'PY'
from pathlib import Path
import re, sys
fill = sys.argv[1] == 'rectangle'
expected = [(x + y * 9 if x else 0) if fill else min(x, 4-y)
            for y in range(5) for x in range(9)]
assert list(map(int, Path('actual').read_text().split())) == expected
loops = re.findall(r'for \((\d+\.\.\d+)\) \|__koru_item', Path('output_emitted.zig').read_text())
assert loops == (['0..5', '1..9'] if fill else ['1..9', '0..4']) + ['0..5', '0..9'], loops
PY
done

# Both axes overflow. Swapping headers would change the first trap from y
# to x. Pin the emitted order without deliberately crashing the test binary.
sed -e 's/1\.\.9/1..10/' -e 's/each x |> for(0\.\.5)/each x |> for(0..6)/' rectangle.k >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
grep -F ') |__koru_item' output_emitted.zig | head -1 | grep -Fq 'for (1..10)'

# Transpose across two arrays. Both axes leave partial tiles.
cat >input.k <<'KORU'
import std/io
import std/grid

std/grid:new(samples, dimensions: 256x256) { n: 0[i64] }
std/grid:new(dest, dimensions: 256x256) { n: 0[i64] }

for(0..67)
    ! each y |> for(0..129)
        ! each x |> std/grid:stored { samples[x, y].n: @as(i64, @intCast(y * 129 + x)) }

for(0..129)
    ! each y |> for(0..67)
        ! each x |> std/grid:stored { dest[x, y].n: samples[y, x].n }

for(0..129)
    ! each y |> for(0..67)
        ! each x |> std/io:print.ln("{{ dest[x, y].n:d }}")
KORU
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
python3 - <<'PY'
from pathlib import Path
assert list(map(int, Path('actual').read_text().split())) == [x*129+y for y in range(129) for x in range(67)]
PY
grep -q '__koru_tile' output_emitted.zig

# The opposite traversal has the same output. A same-grid read aliases
# earlier writes and must preserve source order.
cp input.k transpose.k
sed -e 's/^for(0\.\.129)$/for(0..67)/' -e 's/each y |> for(0\.\.67)/each x |> for(0..129)/' \
    -e 's/each x |> std\/grid:stored { dest/each y |> std\/grid:stored { dest/' \
    -e 's/each x |> std\/io/each y |> std\/io/' transpose.k >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
grep -q '__koru_tile' output_emitted.zig
./output >actual
python3 - <<'PY'
from pathlib import Path
assert list(map(int, Path('actual').read_text().split())) == [x*129+y for x in range(67) for y in range(129)]
PY
sed -e '/new(dest,/d' -e 's/129/67/g' -e 's/dest\[/samples[/g' transpose.k >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_tile' output_emitted.zig; then exit 1; fi
./output >actual
python3 - <<'PY'
from pathlib import Path
assert list(map(int, Path('actual').read_text().split())) == [max(x,y)*67+min(x,y) for y in range(67) for x in range(67)]
PY

# Padding both rows by one cell breaks the stride pattern.
sed 's/256x256/256x257/g' transpose.k >input.k
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
if grep -q '__koru_tile' output_emitted.zig; then exit 1; fi
./output >actual
python3 - <<'PY'
from pathlib import Path
assert list(map(int, Path('actual').read_text().split())) == [x*129+y for y in range(129) for x in range(67)]
PY

# A transpose strides through one grid and walks the other contiguously.
# Put the stride on the padded grid. Both source orders must converge.
cat >input.k <<'KORU'
import std/io
import std/grid

std/grid:new(a, dimensions: 260x512) { n: 0[i64] }
std/grid:new(b, dimensions: 260x513) { n: 0[i64] }
std/grid:new(c, dimensions: 260x512) { n: 0[i64] }

for(0..260)
    ! each y |> for(0..260)
        ! each x |> std/grid:stored { a[x, y].n: @as(i64, @intCast(y * 260 + x + 1)) }

for(2..259)
    ! each y |> for(1..257)
        ! each x |> std/grid:stored { b[x, y].n: a[y, x].n }

for(1..257)
    ! each x |> for(2..259)
        ! each y |> std/grid:stored { b[x, y].n: a[y, x].n }

for(2..259)
    ! each x |> for(1..257)
        ! each y |> std/grid:stored { c[x, y].n: b[y, x].n }

for(1..257)
    ! each y |> for(2..259)
        ! each x |> std/grid:stored { c[x, y].n: b[y, x].n }

for(0..260)
    ! each y |> for(0..260)
        ! each x |> std/io:print.ln("{{ b[x, y].n:d }} {{ c[x, y].n:d }}")
KORU
"${KORUC:-koruc}" input.k -o backend.zig
"$root/backend" output
./output >actual
python3 - <<'PY'
from pathlib import Path
import re
expected = [(x*260+y+1 if 1 <= x < 257 and 2 <= y < 259 else 0,
             y*260+x+1 if 2 <= x < 259 and 1 <= y < 257 else 0)
            for y in range(260) for x in range(260)]
assert [tuple(map(int, line.split())) for line in Path('actual').read_text().splitlines()] == expected
code = Path('output_emitted.zig').read_text()
assert '__koru_tile' not in code
loops = re.findall(r'for \((\d+\.\.\d+)\) \|__koru_item', code)
assert loops == ['0..260']*2 + ['1..257', '2..259']*4 + ['0..260']*2, loops
PY

# Full tiles have fixed bounds even when both origins are nonzero.
# Leave the edge path in place if either span ends one cell later.
cat >full.k <<'KORU'
import std/io
import std/grid

std/grid:new(samples, dimensions: 270x512) { n: 0[i64] }
std/grid:new(dest, dimensions: 300x512) { n: 0[i64] }

for(0..270)
    ! each y |> for(0..300)
        ! each x |> std/grid:stored { samples[x, y].n: @as(i64, @intCast(y * 300 + x + 1)) }

for(3..267)
    ! each x |> for(5..293)
        ! each y |> std/grid:stored { dest[x, y].n: samples[y, x].n }

for(0..300)
    ! each y |> for(0..270)
        ! each x |> std/io:print.ln("{{ dest[x, y].n:d }}")
KORU
for bounds in '267 293' '268 293' '267 294'; do
    read -r xmax ymax <<<"$bounds"
    sed -e "s/3\.\.267/3..$xmax/" -e "s/5\.\.293/5..$ymax/" full.k >input.k
    "${KORUC:-koruc}" input.k -o backend.zig
    "$root/backend" output
    ./output >actual
    python3 - "$xmax" "$ymax" <<'PY'
from pathlib import Path
import sys
w, h = map(int, sys.argv[1:])
assert list(map(int, Path('actual').read_text().split())) == [
    x*300+y+1 if 3 <= x < w and 5 <= y < h else 0
    for y in range(300) for x in range(270)]
code = Path('output_emitted.zig').read_text()
for axis, span in [('x', 8), ('y', 32)]:
    step = str(span) + ';' if (w, h) == (267, 293) else '@min(32,'
    assert f'__koru_tile_end_{axis} = __koru_tile_{axis} + {step}' in code
PY
done
