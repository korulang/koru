"""Koru emit-object adapter for trusted arm64 macOS leaf functions.

Integer arguments arrive in x0..x7 (w0..w7 for 32 bits). Return in x0 or w0.
The author owns the ABI, including register preservation and the return.
"""
import json
import platform
import re
import subprocess
import sys
from pathlib import Path


def assemble(job, output):
    if (platform.system(), platform.machine()) != ("Darwin", "arm64"):
        raise SystemExit("asm[aarch64] requires native Apple Silicon macOS")
    if job["variant"] != "asm[aarch64]":
        raise SystemExit("expected asm[aarch64]")
    symbol = job["symbol"]
    if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", symbol):
        raise SystemExit("invalid assembly symbol")
    scalars = {"i32", "u32", "i64", "u64"}
    params = job["params"]
    if len(params) > 8 or any(p["type"] not in scalars for p in params) or job["result"] not in scalars:
        raise SystemExit("expected up to eight 32/64-bit integer arguments and one integer result")
    if not job["body"].strip():
        raise SystemExit("empty assembly body")
    source = f'.text\n.p2align 2\n.globl _{symbol}\n_{symbol}:\n{job["body"]}\n'
    subprocess.run(["/usr/bin/as", "-arch", "arm64", "-o", output, "-"],
                   input=source, text=True, check=True)


if __name__ == "__main__":
    assemble(json.loads(Path(sys.argv[1]).read_text()), sys.argv[2])
