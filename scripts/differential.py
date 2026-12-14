#!/usr/bin/env python3
"""Replay paired observations and reduce the first disagreement.

From a Koru checkout, build examples/differential/latch.k as described in
docs/DIFFERENTIAL_TESTING.md. Try both mutations described there.

  python3 scripts/differential.py run /path/to/a.out '[499,501,500,501]'
  python3 scripts/differential.py frames 'ref/{tick}.png' 'ours/{tick}.png' 1 3 5 --tolerance 16

run starts a fresh executable with KORU_REPLAY set to a JSON array of integers.
Write one [left,right] JSON line per event to stdout and exit zero even on
disagreement. Each side must advance independently. frames needs Pillow and
selects saved samples only. It cannot reduce the inputs that produced them.
Exit codes: match 0, mismatch 1, invalid measurement 2, unstable replay 3.
"""
import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys


def encode(value):
    return json.dumps(value, allow_nan=False, sort_keys=True, separators=(',', ':'))


def execute(binary, events):
    result = subprocess.run([binary], env=dict(os.environ, KORU_REPLAY=encode(events)),
                            capture_output=True, text=True, timeout=10)
    if result.returncode:
        raise ValueError(f'executable exited {result.returncode}: {result.stderr[:500]}')
    lines = result.stdout.splitlines()
    if len(lines) != len(events):
        raise ValueError(f'expected {len(events)} observations, received {len(lines)}')
    trace = []
    for line in lines:
        pair = json.loads(line)
        if not isinstance(pair, list) or len(pair) != 2:
            raise ValueError('expected [left,right] per event')
        trace.append(None if encode(pair[0]) == encode(pair[1]) else
                     dict(left=pair[0], right=pair[1]))
    return trace


def frame(left, right, tolerance):
    from PIL import Image, ImageChops

    with Image.open(left, formats=['PNG']) as a, Image.open(right, formats=['PNG']) as b:
        if a.size != b.size:
            raise ValueError(f'capture dimensions differ at {left} and {right}')
        a, b = a.convert('RGBA'), b.convert('RGBA')
    # Compare visible RGB over both backgrounds so transparent RGB is ignored.
    peak = Image.new('L', a.size)
    for color in ('black', 'white'):
        bg = Image.new('RGBA', a.size, color)
        diff = ImageChops.difference(Image.alpha_composite(bg, a), Image.alpha_composite(bg, b))
        for channel in diff.split()[:3]:
            peak = ImageChops.lighter(peak, channel)
    mask = peak.point(lambda x: 255 if x > tolerance else 0)
    if mask.getbbox() is None:
        return None
    i = peak.tobytes().index(peak.getextrema()[1])
    xy = i % a.width, i // a.width
    return dict(changed=mask.histogram()[255], box_xyxy=mask.getbbox(), xy=xy,
                left=a.getpixel(xy), right=b.getpixel(xy))


def first(events, trace):
    for index, (event, diff) in enumerate(zip(events, trace, strict=True)):
        if diff is not None:
            return index, dict(event=event, **diff)
    return None


def replay(events, observe):
    # Confirm before reducing. A changing first mismatch cannot serve as a predicate.
    original = first(events, observe(events))
    if first(events, observe(events)) != original:
        return dict(status='inconclusive', reason='unstable first mismatch')
    if original is None:
        return dict(status='match', count=len(events))
    index, signature = original
    # Saved frames are independent. Stateful traces may also fail on one event.
    single = [events[index]]
    prefix = events[:index+1]
    if first(single, observe(single)) == (0, signature):
        reduced = single
    elif first(prefix, observe(prefix)) == original:
        reduced = prefix
    else:
        reduced = events
    # Restart after each deletion. Keep the same event and observed difference.
    # Trials always run from reset. This finds a 1-minimal case, not a global minimum.
    while len(reduced) > 1:
        for i in reversed(range(len(reduced))):
            trial = reduced[:i] + reduced[i+1:]
            hit = first(trial, observe(trial))
            if hit and hit[1] == signature:
                reduced = trial
                break
        else:
            break
    confirmed = first(reduced, observe(reduced))
    if not confirmed or confirmed[1] != signature or first(reduced, observe(reduced)) != confirmed:
        return dict(status='inconclusive', reason='reduced mismatch was unstable')
    return dict(status='mismatch', original=events, first_index=index, difference=signature,
                reduced=reduced, reduced_index=confirmed[0])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest='mode', required=True)
    run = modes.add_parser('run')
    run.add_argument('binary', type=Path)
    run.add_argument('events')
    frames = modes.add_parser('frames')
    frames.add_argument('left')
    frames.add_argument('right')
    frames.add_argument('ticks', nargs='+')
    frames.add_argument('--tolerance', type=int, default=0)
    args = parser.parse_args()
    cmd = [sys.executable, str(Path(__file__).resolve()), args.mode]
    if args.mode == 'run':
        events = json.loads(args.events)
        if not isinstance(events, list) or not events or any(type(x) is not int for x in events):
            raise ValueError('expected a nonempty JSON array of integers')
        binary = str(args.binary.resolve())
        result = replay(events, lambda seq: execute(binary, seq))
        cmd += [binary, encode(result.get('reduced', events))]
    else:
        if not 0 <= args.tolerance <= 255:
            raise ValueError('tolerance must be in 0..255')
        paths = [str(Path(p).absolute()) for p in (args.left, args.right)]
        if any('{tick}' not in p for p in paths):
            raise ValueError('both paths must contain {tick}')

        def observe(ticks):
            return [frame(*(p.replace('{tick}', t) for p in paths), args.tolerance) for t in ticks]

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
