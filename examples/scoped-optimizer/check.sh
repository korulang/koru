#!/bin/bash
# Run from anywhere with a built koruc from this checkout.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
export KORU_STDLIB="$repo/koru_std"
kc=${KORUC:-"$repo/zig-out/bin/koruc"}
work=$(mktemp -d)
echo "Evidence in $work"
cd "$work"
cp "$here/scopes.kz" .
printf '{"paths":{"std":"%s","app":"{{ ENTRY }}"}}\n' "$KORU_STDLIB" >koru.json
check() {
    "$kc" build --release=fast input.k
    cp output_emitted.zig "$1.zig"
    cp a.out "$1.bin"
    "$kc" input.k explain scopes json >"$1.log" 2>&1 || { tail "$1.log"; exit 1; }
    python3 - "$1" <<'PY'
import json,random,re,subprocess,sys
from pathlib import Path
case=sys.argv[1]
rng=random.Random(42)
limit=(2**63-1)//7
factor=5 if case=="retuned" else 7
threshold=(2**63-1)//(factor*factor)
xs=[0,1,5,19,threshold-1,threshold,threshold+1,200000000000000000,limit]
xs += [rng.randrange(limit+1) for _ in range(256)]
out=subprocess.check_output(['./'+case+'.bin'],input=''.join(f'{x}\n' for x in xs),text=True)
def f(x):return x*factor%19*factor%19
assert out.splitlines()==[f'{f(x)} {f(x)} {-f(x)} {-f(x)}' for x in xs]
zig=Path(case+'.zig').read_text()
def body(name):return zig.split('pub const '+name+'_event = struct {',1)[1].split('\n    };',1)[0]
def follow(name):
    dest,=re.findall(r'main_module\.(\w+)_event\.handler\(',body(name))
    return dest
report=json.loads(next(line for line in Path(case+'.log').read_text().splitlines()
                       if line.startswith('{"app/scopes":')))['app/scopes']
assert len(report)==(0 if case=='control' else 2),report
for i,root in enumerate(['simulate','inspect']):
    mid=follow(root)
    leaf=follow(mid)
    code=body(leaf)
    print(case,root,mid,leaf,flush=True)
    if case=='control':
        assert (mid,leaf)==('relay','twice')
    else:
        mode='compose' if i==(case=='swapped') else 'inline'
        order='compose, inline' if mode=='compose' else 'inline, compose'
        assert report[root+' -> relay -> twice']==dict(order=order,implementation=leaf,applied=mode)
        assert (mid,leaf)==('relay__'+mode,'twice__'+mode)
        assert ('__koru_compose_rem' in code)==(mode=='compose')
        assert code.count('@rem(')==(3 if mode=='compose' else 2)
        # A stale, overly conservative guard still passes every numeric check.
        if mode=='compose':
            assert f'>= -{threshold} and __koru_compose_rem <= {threshold}' in code
            assert f'@rem(__koru_compose_rem * {factor*factor}, 19)' in code
        else:
            assert code.count(f'* {factor}), 19)')==2
print('passed',len(xs),'magnitudes, both signs, both callers')
PY
}
cp "$here/input.k" input.k
check original
sed -e 's/{ compose, inline }/{ temp }/' -e 's/{ inline, compose }/{ compose, inline }/' -e 's/{ temp }/{ inline, compose }/' "$here/input.k" >input.k
check swapped
sed 's/x \* 7, 19/x * 5, 19/' "$here/input.k" >input.k
check retuned
sed '/^app\/scopes:apply/d' "$here/input.k" >input.k
check control
