#!/usr/bin/env python3
"""emitted-byte-scans — hand-rolled per-byte loops in emitted Zig templates.

Two shapes the json.parse/parser.kz sweep proved recur:

  1. `for (a, b) |x, y| { if (x != y) ... }` — per-byte equality where
     std.mem.eql (SIMD) exists. No legitimate exception: memcmp always wins.
  2. `while (... < ...len ...)` whose body indexes a slice directly
     (`s[i]`, `s[p.*]`) and advances by `+= 1` — a byte-scan where
     std.mem.indexOfScalar/indexOfAny or a class table may apply.

The documented exception class: match-driven position loops
(`while (__koru_pos <= s.len)` calling matcher fns — regex.scan) do not
index bytes in the loop body, so they never match shape 2. Genuinely
unbounded scans that DO index bytes still need review: they sit in
emitted-byte-scans.allow with a reason, same idiom as emitted-while.allow.

Usage: check_emitted_byte_scans.py <corpus_dir> [allow_file]
"""

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from emitted_zig import extract_spans, normalize, run_check


class Site:
    __slots__ = ("file", "line", "fingerprint")

    def __init__(self, file, line, fingerprint):
        self.file = file
        self.line = line
        self.fingerprint = fingerprint


# for (a, b) |x, y| ... x != y ... — pairwise byte-compare loop
FOR_CMP = re.compile(
    r"for\s*\(([^()]*),([^()]*)\)\s*\|(\w+)\s*,\s*(\w+)\|[^;{]*\{(?:[^{}]|\{[^{}]*\})*?\b\3\s*!=\s*\4\b",
    re.S,
)
# while (...len...) — candidate byte-scan; confirmed by window check below
WHILE_HEAD = re.compile(r"while\s*\([^)]*\.len[^)]*\)")
IDX = re.compile(r"\[[A-Za-z_][\w.*+\-]*\]")
ADVANCE = re.compile(r"\+=\s*1\b")


def scan_spans(spans):
    sites = []
    for span in spans:
        text = span.text
        for m in FOR_CMP.finditer(text):
            frag = m.group(0)
            sites.append(Site(span.file, span.line_of(m.start()), "for-cmp " + normalize(frag[:120])))
        for m in WHILE_HEAD.finditer(text):
            window = text[m.start() : m.start() + 400]
            # byte-scan signature: direct slice indexing AND a +1 advance —
            # match-driven position loops call matchers instead of indexing.
            if IDX.search(window) and ADVANCE.search(window):
                sites.append(Site(span.file, span.line_of(m.start()), "while-scan " + normalize(window[:120])))
    return sites


def controls():
    fixture = "\n".join(
        [
            "~proc gen|zig {",
            '    const a = std.fmt.allocPrint(x, "fn eq_{s}(a: []const u8, b: []const u8) bool {{ for (a, b) |x, y| {{ if (x != y) return false; }} return true; }}\\n", .{sfx}) catch unreachable;',
            '    const b = std.fmt.allocPrint(x, "fn scan_{s}(s: []const u8, p: *usize) void {{ while (p.* < s.len) : (p.* += 1) {{ const c = s[p.*]; if (c == 34) return; }} }}\\n", .{sfx}) catch unreachable;',
            '    const c = std.fmt.allocPrint(x, "fn search_{s}(s: []const u8) void {{ var pos: usize = 0; while (pos <= s.len) {{ if (match(s, pos)) |r| return r; pos += 1; }} }}\\n", .{sfx}) catch unreachable;',
            "}",
        ]
    )
    import tempfile, os

    fd, tmp = tempfile.mkstemp(suffix=".kz")
    os.write(fd, fixture.encode())
    os.close(fd)
    try:
        sites = scan_spans(extract_spans(tmp))
    finally:
        os.unlink(tmp)
    broken = []
    kinds = [s.fingerprint.split(" ", 1)[0] for s in sites]
    if "for-cmp" not in kinds:
        broken.append("must-match: per-byte for-compare was not flagged")
    if "while-scan" not in kinds:
        broken.append("must-match: while byte-scan with indexing was not flagged")
    if len(sites) != 2:
        broken.append(f"control fixture yielded {len(sites)} sites, expected exactly 2 (match-driven search loop must NOT match)")
    return broken


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("usage: check_emitted_byte_scans.py <corpus_dir> [allow_file]")
        sys.exit(2)
    corpus_dir = sys.argv[1]
    allow = sys.argv[2] if len(sys.argv) > 2 else None
    run_check("emitted-byte-scans", corpus_dir, allow, scan_spans, controls)
