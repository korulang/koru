#!/usr/bin/env python3
"""Replay paired observations and reduce the first disagreement.

From a Koru checkout, build examples/differential/latch.k as described in
docs/DIFFERENTIAL_TESTING.md. Try both mutations described there.

  python3 scripts/differential.py run /path/to/a.out '[499,501,500,501]'
  python3 scripts/differential.py frames 'ref/{tick}.png' 'ours/{tick}.png' 1 3 5 --tolerance 16

run starts a fresh executable with KORU_REPLAY set to a JSON array of inputs.
Write one [left,right] JSON line per event to stdout and exit zero even on
disagreement. With --against, each executable writes one JSON value per event
instead. Each side must advance independently. An optional --oracle
executable receives the same KORU_REPLAY and writes one JSON value per event.
All observations must agree, including on each reduction trial. frames needs Pillow and
selects saved samples only. It cannot reduce the inputs that produced them.
Exit codes: match 0, mismatch 1, invalid measurement 2, unstable replay 3.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys


def encode(value):
    return json.dumps(value, allow_nan=False, sort_keys=True, separators=(',', ':'))


def observations(binary, events, role):
    result = subprocess.run([binary], env=dict(os.environ, KORU_REPLAY=encode(events)),
                            capture_output=True, text=True, timeout=10)
    if result.returncode:
        raise ValueError(f'{role} exited {result.returncode}: {result.stderr[:500]}')
    lines = result.stdout.splitlines()
    if len(lines) != len(events):
        raise ValueError(f'{role} expected {len(events)} observations, received {len(lines)}')
    try:
        return [json.loads(line) for line in lines]
    except ValueError as exc:
        raise ValueError(f'{role} emitted invalid JSON: {exc}') from exc


class Trace(list):
    """Retain observations omitted from the difference report for reset checks."""

    def __init__(self):
        super().__init__()
        self.evidence = []


def execute(binary, events, oracle=None, *, against=None):
    if against is None:
        pairs = observations(binary, events, 'executable')
        if any(not isinstance(pair, list) or len(pair) != 2 for pair in pairs):
            raise ValueError('expected [left,right] per event')
    else:
        pairs = zip(observations(binary, events, 'left'),
                    observations(against, events, 'right'), strict=True)
    reference = observations(oracle, events, 'oracle') if oracle is not None else None
    trace = Trace()
    for i, (left, right) in enumerate(pairs):
        values = dict(left=left, right=right)
        if reference is not None:
            values['oracle'] = reference[i]
        if len({encode(v) for v in values.values()}) == 1:
            trace.evidence.append(left)
            trace.append(None)
        else:
            trace.append(values)
    return trace


def observe_frames(pairs, tolerance):
    """Keep the visible contents of both sides stable, even when the diff is identical."""
    trace = Trace()
    for left, right in pairs:
        trace.append(frame(left, right, tolerance, evidence=trace.evidence))
    return trace


def frame(left, right, tolerance, *, evidence=None):
    from PIL import Image, ImageChops

    with Image.open(left, formats=['PNG']) as a, Image.open(right, formats=['PNG']) as b:
        if a.size != b.size:
            raise ValueError(f'capture dimensions differ at {left} and {right}')
        a, b = a.convert('RGBA'), b.convert('RGBA')
    # Compare visible RGB over both backgrounds so transparent RGB is ignored.
    peak = Image.new('L', a.size)
    digest = hashlib.sha256() if evidence is not None else None
    for color in ('black', 'white'):
        bg = Image.new('RGBA', a.size, color)
        first_view = Image.alpha_composite(bg, a)
        second_view = Image.alpha_composite(bg, b)
        if digest is not None:
            digest.update(first_view.tobytes())
            digest.update(second_view.tobytes())
        diff = ImageChops.difference(first_view, second_view)
        for channel in diff.split()[:3]:
            peak = ImageChops.lighter(peak, channel)
    if digest is not None:
        evidence.append((a.size, digest.hexdigest()))
    mask = peak.point(lambda x: 255 if x > tolerance else 0)
    if mask.getbbox() is None:
        return None
    i = peak.tobytes().index(peak.getextrema()[1])
    xy = i % a.width, i // a.width
    return dict(changed=mask.histogram()[255], box_xyxy=mask.getbbox(), xy=xy,
                left=a.getpixel(xy), right=b.getpixel(xy))


def first(events, trace):
    # An early mismatch can stop iteration before strict zip sees a short trace.
    if len(trace) != len(events):
        raise ValueError(f'expected {len(events)} observations, received {len(trace)}')
    for index, (event, diff) in enumerate(zip(events, trace, strict=True)):
        if diff is not None:
            return index, dict(event=event, **diff)
    return None


def same(a, b):
    # Use the same JSON identity for reduction and comparison (True != 1).
    return encode(a) == encode(b)


def repeatable(a, b):
    if isinstance(a, Trace) != isinstance(b, Trace):
        return False
    if isinstance(a, Trace):
        return same(a, b) and same(a.evidence, b.evidence)
    return same(a, b)


def replay(events, observe):
    # Confirm before reducing. A changing first mismatch cannot serve as a predicate.
    initial = observe(events)
    original = first(events, initial)
    if not repeatable(initial, observe(events)):
        return dict(status='inconclusive', reason='unstable observations after reset')
    if original is None:
        return dict(status='match', count=len(events))
    index, signature = original
    # Saved frames are independent. Stateful traces may also fail on one event.
    single = [events[index]]
    prefix = events[:index+1]
    reduced, selected = events, initial
    if len(single) < len(events):
        candidate = observe(single)
        if same(first(single, candidate), (0, signature)):
            reduced, selected = single, candidate
    if 1 < len(prefix) < len(reduced):
        candidate = observe(prefix)
        if same(first(prefix, candidate), original):
            reduced, selected = prefix, candidate
    # Restart after each deletion. Keep the same event and observed difference.
    # Trials always run from reset. This finds a 1-minimal case, not a global minimum.
    while len(reduced) > 1:
        for i in reversed(range(len(reduced))):
            trial = reduced[:i] + reduced[i+1:]
            candidate = observe(trial)
            hit = first(trial, candidate)
            if hit and same(hit[1], signature):
                reduced, selected = trial, candidate
                break
        else:
            break
    final = observe(reduced)
    confirmed = first(reduced, final)
    if (not confirmed or not same(confirmed[1], signature)
            or not repeatable(selected, final) or not repeatable(final, observe(reduced))):
        return dict(status='inconclusive', reason='reduced mismatch was unstable')
    return dict(status='mismatch', original=events, first_index=index, difference=signature,
                reduced=reduced, reduced_index=confirmed[0])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest='mode', required=True)
    run = modes.add_parser('run')
    run.add_argument('binary', type=Path)
    run.add_argument('events')
    run.add_argument('--against', type=Path, help='compare two programs that each emit one value per event')
    run.add_argument('--oracle', type=Path, help='independent executable returning one value per event')
    frames = modes.add_parser('frames')
    frames.add_argument('left')
    frames.add_argument('right')
    frames.add_argument('ticks', nargs='+')
    frames.add_argument('--tolerance', type=int, default=0)
    args = parser.parse_args()
    cmd = [sys.executable, str(Path(__file__).resolve()), args.mode]
    if args.mode == 'run':
        events = json.loads(args.events)
        if not isinstance(events, list) or not events:
            raise ValueError('expected a nonempty JSON array')
        binary = str(args.binary.resolve())
        oracle = str(args.oracle.resolve()) if args.oracle else None
        against = str(args.against.resolve()) if args.against else None
        result = replay(events, lambda seq: execute(binary, seq, oracle, against=against))
        cmd += [binary, encode(result.get('reduced', events))]
        if against is not None:
            cmd += ['--against', against]
            result['against'] = against
        if oracle is not None:
            cmd += ['--oracle', oracle]
            result['oracle'] = oracle
    else:
        if not 0 <= args.tolerance <= 255:
            raise ValueError('tolerance must be in 0..255')
        paths = [str(Path(p).absolute()) for p in (args.left, args.right)]
        if any('{tick}' not in p for p in paths):
            raise ValueError('both paths must contain {tick}')

        def observe(ticks):
            pairs = [(paths[0].replace('{tick}', t), paths[1].replace('{tick}', t)) for t in ticks]
            return observe_frames(pairs, args.tolerance)

        result = replay(args.ticks, observe)
        result['tolerance'] = args.tolerance
        cmd += paths + result.get('reduced', args.ticks) + ['--tolerance', str(args.tolerance)]
    result.update(mode=args.mode, replay=shlex.join(cmd))
    print(json.dumps(result, indent=2))
    return {'match': 0, 'mismatch': 1, 'inconclusive': 3}[result['status']]


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (ValueError, OSError, ImportError, subprocess.TimeoutExpired) as exc:
        print(json.dumps(dict(status='error', reason=str(exc))))
        sys.exit(2)
