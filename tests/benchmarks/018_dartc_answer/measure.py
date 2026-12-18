#!/usr/bin/env python3
"""dartc bench protocol, three columns: koru / dartc / Dart SDK.

6 timed runs per binary, order rotated each round; peak RSS from a
separate `/usr/bin/time -l` run; stdout oracle-checked against the SDK
binary. Expects ./build/<prog>/{a.out,dartc,sdk} from run.sh.
"""
import subprocess, sys, os, re, statistics, time

PROGRAMS = {
    "sum":        ["37"],
    "record_sum": ["37"],
    "sieve":      [],
    "trees":      [],
}
ORDER = ["koru", "dartc", "sdk"]

def exe(prog, comp):
    return f"build/{prog}/" + {"koru": "a.out", "dartc": "dartc", "sdk": "sdk"}[comp]

def run(path, args):
    t0 = time.perf_counter_ns()
    p = subprocess.run([path] + args, capture_output=True)
    dt = time.perf_counter_ns() - t0
    if p.returncode != 0:
        raise RuntimeError(f"{path} exit {p.returncode}: {p.stderr[:200]}")
    return p.stdout, dt

def peak_rss(path, args):
    p = subprocess.run(["/usr/bin/time", "-l", path] + args,
                       capture_output=True, text=True)
    m = re.search(r"^\s*(\d+)\s+maximum resident set size\s*$", p.stderr, re.M)
    return int(m.group(1))

def mib(n): return n / 1048576

print("| Program | Compiler | Size | Peak RSS | Time |")
print("| --- | --- | ---: | ---: | ---: |")
for prog, args in PROGRAMS.items():
    expected = run(exe(prog, "sdk"), args)[0]
    times = {c: [] for c in ORDER}
    for c in ORDER:
        out, _ = run(exe(prog, c), args)
        if out != expected:
            print(f"!! {prog}/{c} OUTPUT MISMATCH", file=sys.stderr); sys.exit(1)
    for r in range(6):
        order = ORDER if r % 2 == 0 else ORDER[::-1]
        for c in order:
            _, dt = run(exe(prog, c), args)
            times[c].append(dt)
    for c in ORDER:
        path = exe(prog, c)
        size = os.path.getsize(path)
        rss = mib(peak_rss(path, args))
        t = statistics.median(times[c]) / 1e6
        print(f"| {prog} | {c} | {size/1048576:.2f} MiB | {rss:.2f} MiB | {t:.2f} ms |")
