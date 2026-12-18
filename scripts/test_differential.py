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

from differential import execute, observe_frames, replay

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

    def test_independent_oracle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pair, oracle = root/'pair', root/'independent model'
            header = ('#!/usr/bin/env python3\nimport os, json\n'
                      'for n in json.loads(os.environ["KORU_REPLAY"]):\n')
            pair.write_text(header + '    x = 3 if n == 2 else n\n    print(json.dumps([x, x]))\n')
            oracle.write_text(header + '    print(json.dumps(n))\n')
            pair.chmod(0o755)
            oracle.chmod(0o755)
            args = ('run', pair, '[0,1,2,3]')
            self.assertEqual(self.invoke(0, *args)['count'], 4)
            result = self.invoke(1, *args, '--oracle', oracle)
            self.assertEqual(result['reduced'], [2])
            self.assertEqual(result['difference'], dict(event=2, left=3, right=3, oracle=2))
            self.assertEqual(self.invoke(0, 'run', pair, '[0,1]', '--oracle', oracle)['count'], 2)
            structured = '[{"lo":1,"hi":2,"dx":-1}]'
            self.assertEqual(self.invoke(0, 'run', pair, structured, '--oracle', oracle)['count'], 1)
            oracle.write_text(header + '    pass\n')
            self.assertIn('oracle', self.invoke(2, *args, '--oracle', oracle)['reason'])

    def test_separate_programs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            left, right, oracle = (root/name for name in ('left', 'right side', 'model'))
            header = ('#!/usr/bin/env python3\nimport os, json\nstate = 0\n'
                      'for n in json.loads(os.environ["KORU_REPLAY"]):\n')
            for program in (left, right, oracle):
                step = 'n' if program == right else 'n or state'
                program.write_text(header + f'    state = {step}\n    print(json.dumps([n, state]))\n')
                program.chmod(0o755)
            args = ('run', left, '[0,1,1,0,2]', '--against', right)
            self.assertEqual(self.invoke(0, 'run', left, '[0,1,2]', '--against', right)['count'], 3)
            self.assertEqual(self.invoke(1, *args)['reduced'], [1, 0])
            result = self.invoke(1, *args, '--oracle', oracle)
            self.assertEqual(result['difference'], dict(event=0, left=[0, 1], right=[0, 0], oracle=[0, 1]))
            right.write_text(header + '    pass\n')
            self.assertIn('right expected', self.invoke(2, *args)['reason'])

    def test_preserve_first_failure(self):
        def observe(seq):
            return [dict(left=1, right=0) if x == 0 and 1 in seq[:i] else
                    dict(left=2, right=3) if x == 2 else None for i, x in enumerate(seq)]
        self.assertEqual(replay([9, 1, 9, 0, 2], observe)['reduced'], [1, 0])

    def test_unstable(self):
        responses = iter([[None], [dict(left=1, right=0)]])
        self.assertEqual(replay([0], lambda _: next(responses))['status'], 'inconclusive')

    def test_shared_drift(self):
        for suffix in ('', '\n[1,0]'):
            with self.subTest(suffix=suffix), patch('subprocess.run') as run:
                run.side_effect = [subprocess.CompletedProcess([], 0, line + suffix, '')
                                   for line in ('[true,true]', '[1,1]')]
                events = [0, 1] if suffix else [0]
                result = replay(events, lambda seq: execute('unused', seq))
                self.assertEqual(result['status'], 'inconclusive')

    def test_reduced_history_drift(self):
        # The trigger and failure stay fixed. The shared observation on the
        # selected prefix changes once, then stays at its new value.
        visits = 0

        def observe(seq):
            nonlocal visits
            if seq == [1, 2]:
                visits += 1
            shared = 42 if visits == 1 else 43
            lines = [f'[{shared},{shared}]' if x == 1 else
                     '[1,0]' if x == 2 and 1 in seq else '[0,0]' for x in seq]
            with patch('subprocess.run', return_value=subprocess.CompletedProcess(
                    [], 0, '\n'.join(lines), '')):
                return execute('unused', seq)

        result = replay([1, 2, 3], observe)
        self.assertEqual(result['status'], 'inconclusive')

    def test_incomplete_after_first_mismatch(self):
        with self.assertRaisesRegex(ValueError, 'observations'):
            replay([1, 2], lambda seq: [dict(left=1, right=0)])

    def test_typed_signature(self):
        # Python equates True and 1. They are distinct JSON observations.
        responses = iter([[dict(left=True, right=0)], [dict(left=1, right=0)]])
        self.assertEqual(replay([0], lambda _: next(responses))['status'], 'inconclusive')

    def test_invalid_traces(self):
        for stdout in ('', '[1,1]\n[1,1]', '1', '[1]', '[NaN,NaN]'):
            with self.subTest(stdout=stdout), patch('subprocess.run') as run:
                run.return_value = subprocess.CompletedProcess([], 0, stdout, '')
                with self.assertRaises(ValueError):
                    execute('unused', [1])

    @unittest.skipUnless(os.getenv('KORUC'), 'set KORUC to build the obligation traces')
    def test_obligation_oracle(self):
        repo = Path(__file__).resolve().parents[1]
        compiler = Path(os.environ['KORUC']).resolve()
        source = (repo/'tests/regression/300_ADVANCED_FEATURES/335_OBLIGATION_STRESS'
                  /'335_063_replay_effect_discharge/input.kz').read_text()
        toolchain = '+leanprover/lean4:v4.25.0'
        model = (repo/'examples/differential/obligation.lean').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            oracle = root/'oracle'
            (root/'model.lean').write_text(model + '\n#print axioms releaseOnceLast\n')
            proof = subprocess.run(['lean', toolchain, '-c', 'model.c', 'model.lean'],
                                   cwd=root, capture_output=True, text=True, timeout=60)
            self.assertEqual(proof.returncode, 0, proof.stdout + proof.stderr)
            self.assertEqual(proof.stdout.strip(), "'releaseOnceLast' depends on axioms: [propext]")
            subprocess.run(['leanc', toolchain, '-o', oracle, 'model.c'], cwd=root,
                           check=True, timeout=60)
            for case, body in [('base', source), ('shared', source.replace(
                    'write("A"); return n;', 'write("A"); return if (n == 2) n + 1 else n;'))]:
                work = root/case
                work.mkdir()
                (work/'input.kz').write_text(body)
                subprocess.run([compiler, 'input.kz'], cwd=work, check=True, timeout=300)
                args = ('run', work/'a.out', json.dumps(list(range(257))))
                if case == 'base':
                    self.assertEqual(self.invoke(0, *args, '--oracle', oracle)['count'], 257)
                else:
                    self.assertEqual(self.invoke(0, *args)['count'], 257)
                    result = self.invoke(1, *args, '--oracle', oracle)
                    self.assertEqual(result['reduced'], [2])
                    self.assertEqual(result['difference'], dict(
                        event=2, left='AI0I1R3', right='AI0I1R3', oracle='AI0I1R2'))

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

    @unittest.skipUnless(Image and os.getenv('KORUC'), 'full experiment requires Pillow and Lean')
    def test_composite_bound(self):
        # Check the same definition Lean proved against Pillow for every
        # possible foreground byte, alpha byte and opaque background byte.
        repo = Path(__file__).resolve().parents[1]
        toolchain = '+leanprover/lean4:v4.25.0'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'composite.lean').write_bytes((repo/'examples/differential/composite.lean').read_bytes())
            proof = subprocess.run(['lean', toolchain, '-c', 'composite.c', 'composite.lean'],
                                   cwd=root, capture_output=True, text=True, timeout=60)
            self.assertEqual(proof.returncode, 0, proof.stdout + proof.stderr)
            self.assertEqual(proof.stdout.splitlines(), [
                "'allBackgrounds' depends on axioms: [propext, Quot.sound]",
                "'tight' does not depend on any axioms"])
            subprocess.run(['leanc', toolchain, '-O2', '-o', 'model', 'composite.c'],
                           cwd=root, check=True, timeout=60)
            table = subprocess.check_output([root/'model'], cwd=root, timeout=30)
        self.assertEqual(len(table), 256**3)
        rgba = b''.join(bytes((c, c, c, a)) for a in range(256) for c in range(256))
        source = Image.frombytes('RGBA', (256, 256), rgba)
        for b in range(256):
            background = Image.new('RGBA', source.size, (b, b, b, 255))
            actual = Image.alpha_composite(background, source).getchannel(0).tobytes()
            expected = table[b*65536:(b+1)*65536]
            if actual != expected:
                i = next(i for i, v in enumerate(actual) if v != expected[i])
                self.fail(f'background={b} alpha={i//256} color={i%256}: '
                          f'Pillow={actual[i]} Lean={expected[i]}')

    @unittest.skipUnless(Image, 'requires Pillow')
    def test_endpoint_rounding(self):
        # Black and white agree exactly. Gray 128 separates these pixels.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            gray = Image.new('RGBA', (1, 1), (128, 128, 128, 255))
            values = []
            for side, red in [('left', 0), ('right', 1)]:
                pixel = Image.new('RGBA', (1, 1), (red, 0, 0, 1))
                pixel.save(root/f'{side}-1.png')
                values.append(Image.alpha_composite(gray, pixel).getpixel((0, 0))[0])
            self.invoke(0, 'frames', root/'left-{tick}.png', root/'right-{tick}.png', '1')
            self.assertEqual(values, [127, 128])

    @unittest.skipUnless(Image, 'requires Pillow')
    def test_frame_stability(self):
        with tempfile.TemporaryDirectory() as tmp:
            left, right = Path(tmp)/'l.png', Path(tmp)/'r.png'
            for mismatch, alpha, expected in [(False, 255, 'inconclusive'),
                                               (True, 255, 'inconclusive'),
                                               (False, 0, 'match')]:
                with self.subTest(mismatch=mismatch, alpha=alpha):
                    values = iter([30, 60])

                    def observe(ticks):
                        # The second pixel drifts on both sides while the
                        # first pixel keeps the same optional disagreement.
                        red = next(values)
                        for path, level in ((left, 0), (right, 255 if mismatch else 0)):
                            image = Image.new('RGBA', (2, 1), (red, 0, 0, alpha))
                            image.putpixel((0, 0), (level, 0, 0, 255))
                            image.save(path)
                        return observe_frames([(left, right) for _ in ticks], 0)

                    self.assertEqual(replay([1], observe)['status'], expected)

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
