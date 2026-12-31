#!/bin/bash
set -eu
python3 - <<'PY'
import subprocess

# Each tuple is (key, left subtree, right subtree). A leaf is just its key.
base = (40, (20, 10, 30), (60, 50, (70, None, 80)))
root = (60, (40, (20, 10, 30), 50), (70, None, 80))
left = (60, (40, (30, (20, 10, None), None), 50), (70, None, 80))
right = (60, (40, (30, (20, 10, None), None), 50), (80, 70, None))
lines = iter(subprocess.check_output(['./output'], text=True).splitlines())
ids = {}
for event, shape in [(None, base), ('promoted 60', root), ('promoted 30', left),
                     ('promoted 80', right), ('no-right', right)]:
    if event:
        assert next(lines) == event
    label, head = next(lines).split()
    assert label == 'root'
    rows = [tuple(map(int, next(lines).split())) for _ in range(8)]
    handles = {key: h for h, key, *_ in rows}
    assert sorted(handles) == list(range(10, 81, 10))
    assert len(set(handles.values())) == 8 and -1 not in handles.values()
    if ids:
        assert ids == handles
    ids = handles
    expected = {}
    def visit(node, parent):
        if node is None:
            return -1
        key, lo, hi = node if isinstance(node, tuple) else (node, None, None)
        h = ids[key]
        expected[h] = (key, int(key == 80), parent, visit(lo, h), visit(hi, h))
        return h
    assert int(head) == visit(shape, -1)
    for h, *fields in rows:
        assert tuple(fields) == expected[h], (event, h, fields, expected[h])
assert list(lines) == ['full']
PY
