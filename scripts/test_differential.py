"""Run with python3 scripts/test_differential.py. Set KORUC to a built compiler for the full experiment.

KORUC=./zig-out/bin/koruc python3 scripts/test_differential.py -v
Requires Lean 4.25.0 via elan for proofs and Pillow for frames.
LATCH_DIR can point to an existing base, lean and zig build tree for quick reruns.
"""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from differential import execute, replay

try:
    from PIL import Image
except ImportError:
    Image = None


class Comparison(unittest.TestCase):
    def invoke(self, code, *args):
        cmd = [sys.executable, str(Path(__file__).with_name('differential.py')), *args]
        proc = subprocess.run(cmd, capture_output=True, text=True)
        self.assertEqual(proc.returncode, code, proc.stdout + proc.stderr)
        result = json.loads(proc.stdout)
        if code == 1:
            again = subprocess.run(shlex.split(result['replay']), capture_output=True, text=True)
            self.assertEqual(again.returncode, 1, again.stdout + again.stderr)
            self.assertEqual(json.loads(again.stdout)['difference'], result['difference'])
        return result

    def test_preserve_first_failure(self):
        def observe(seq):
            return [dict(left=1, right=0) if x == 0 and 1 in seq[:i] else
                    dict(left=2, right=3) if x == 2 else None for i, x in enumerate(seq)]
        self.assertEqual(replay([9, 1, 9, 0, 2], observe)['reduced'], [1, 0])

    def test_unstable(self):
        responses = iter([[None], [dict(left=1, right=0)]])
        self.assertEqual(replay([0], lambda _: next(responses))['status'], 'inconclusive')

    def test_invalid_traces(self):
        for stdout in ('', '[1,1]\n[1,1]', '1', '[1]', '[NaN,NaN]'):
            with self.subTest(stdout=stdout), patch('subprocess.run') as run:
                run.return_value = subprocess.CompletedProcess([], 0, stdout, '')
                with self.assertRaises(ValueError):
                    execute('unused', [1])

    @unittest.skipUnless(os.getenv('KORUC') or os.getenv('LATCH_DIR'), 'set KORUC to build examples')
    def test_latch(self):
        repo = Path(__file__).resolve().parents[1]
        if os.getenv('LATCH_DIR'):
            root = Path(os.environ['LATCH_DIR'])
        else:
            temp = tempfile.TemporaryDirectory()
            self.addCleanup(temp.cleanup)
            root = Path(temp.name)
            compiler = Path(os.environ['KORUC']).resolve()
            source = (repo/'examples/differential/latch.k').read_text()
            for name, body in {
                'base': source,
                'lean': source.replace('width < 500', 'width <= 500'),
                'zig': source.replace('width == 500', 'width < 500'),
            }.items():
                case = root/name
                case.mkdir()
                (case/'input.k').write_text(body)
                subprocess.run([compiler, 'input.k'], cwd=case, check=True, timeout=300)
        # Exercise the same theorem readers run from the design note.
        doc = (repo/'docs/DIFFERENTIAL_TESTING.md').read_text()
        theorem = doc.split("<<'LEAN'\n", 1)[1].split('\nLEAN\n', 1)[0]
        for name in ('base', 'lean', 'zig'):
            definition = (root/name/'koru_lean_latchWidth.lean').read_text()
            proof = subprocess.run(['lean', '+leanprover/lean4:v4.25.0', '--stdin'],
                                   input=definition + '\n' + theorem, text=True,
                                   capture_output=True, timeout=30)
            output = proof.stdout + proof.stderr
            if name == 'lean':
                self.assertNotEqual(proof.returncode, 0)
                self.assertIn('unsolved goals', output)
            else:
                self.assertEqual(proof.returncode, 0, output)
                self.assertIn("'hold' depends on axioms: [propext]", output)
                self.assertNotIn('sorryAx', output)
        inputs = '[499,501,500,501]'
        self.assertEqual(self.invoke(0, 'run', root/'base/a.out', inputs)['count'], 4)
        self.invoke(2, 'run', root/'base/a.out', '[1,2,3,4,5]')
        for name, left in [('lean', 1), ('zig', 0)]:
            result = self.invoke(1, 'run', root/name/'a.out', inputs)
            self.assertEqual(result['reduced'], [501, 500])
            self.assertEqual(result['difference'], dict(event=500, left=left, right=1-left))

    @unittest.skipUnless(Image, 'requires Pillow')
    def test_frames(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            args = ('frames', root/'left-{tick}.png', root/'right-{tick}.png')
            for side, value in [('left', 0), ('right', 255)]:
                Image.new('RGBA', (2, 1), (value, 0, 0, 0)).save(root/f'{side}-1.png')
                Image.new('RGBA', (2, 1), (0, 0, 0, value)).save(root/f'{side}-2.png')
            self.invoke(0, *args, '1')
            self.invoke(0, *args, '2', '--tolerance', '255')
            result = self.invoke(1, *args, '1', '2')
            self.assertEqual(result['reduced'], ['2'])
            self.assertEqual(result['difference']['changed'], 2)
            self.invoke(2, *args, '1', '2', '3')


if __name__ == '__main__':
    unittest.main()
