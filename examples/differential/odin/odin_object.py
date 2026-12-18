#!/usr/bin/env python3
"""Build one relocatable object from a Koru emit-object request and Odin sources.

Usage: python3 odin_object.py [source.odin ...] REQUEST OUTPUT

The request is the JSON object supplied by Koru's emit-object command contract.
Every source must be part of one package. With no source, the generated export
is the whole package. Odin is resolved from ODIN, falling back to "odin".
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_PACKAGE = "koru_odin_object"
EXPORT_NAME = "koru_object_export.odin"
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
PACKAGE_LINE = re.compile(r"package\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?://.*)?\Z")


def odin_tool():
    return os.environ.get("ODIN") or "odin"


def package_of(path):
    text = path.read_text(encoding="utf-8")
    in_block = False
    for raw in text.splitlines():
        line = raw.strip()
        while line:
            if in_block:
                end = line.find("*/")
                if end < 0:
                    line = ""
                    break
                line = line[end + 2:].strip()
                in_block = False
                continue
            if line.startswith("//"):
                line = ""
                break
            if line.startswith("/*"):
                in_block = True
                line = line[2:].strip()
                continue
            break
        if not line:
            continue
        match = PACKAGE_LINE.fullmatch(line)
        if not match:
            raise ValueError(f"{path}: first declaration is not a package clause")
        return match.group(1)
    raise ValueError(f"{path}: missing package clause")


def validate_request(job):
    if not isinstance(job, dict):
        raise ValueError("request is not a JSON object")
    symbol = job.get("symbol")
    result = job.get("result")
    params = job.get("params")
    body = job.get("body")
    if not isinstance(symbol, str) or not IDENTIFIER.fullmatch(symbol):
        raise ValueError("request symbol is not an Odin identifier")
    if result != "i32" or not isinstance(params, list) or any(
            not isinstance(p, dict) or p.get("type") != "i32" or
            not isinstance(p.get("name"), str) or not IDENTIFIER.fullmatch(p["name"])
            for p in params):
        raise ValueError("expected i32 scalar arguments and result")
    names = [p["name"] for p in params]
    if len(set(names)) != len(names):
        raise ValueError("request argument names must be unique")
    if not isinstance(body, str) or not body.strip():
        raise ValueError("request body must be nonempty Odin source")
    return symbol, params, body


def copy_sources(paths, work):
    package = DEFAULT_PACKAGE
    seen = set()
    for source in paths:
        if source.suffix != ".odin":
            raise ValueError(f"{source}: source name must end in .odin")
        if not source.is_file():
            raise ValueError(f"{source}: source file not found")
        name = source.name
        if name == EXPORT_NAME or name in seen:
            raise ValueError(f"{source}: source file names must be distinct")
        seen.add(name)
        found = package_of(source)
        if len(seen) == 1:
            package = found
        elif found != package:
            raise ValueError(f"{source}: package {found} does not match {package}")
        shutil.copyfile(source, work / name)
    return package


def emit(sources, request, output):
    job = json.loads(Path(request).read_text(encoding="utf-8"))
    symbol, params, body = validate_request(job)
    tool = shutil.which(odin_tool())
    if not tool:
        raise ValueError(f"|odin needs {odin_tool()!r}. Set ODIN or put odin on PATH and check koruc input.k deps.")
    output = Path(output).resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        package = copy_sources([Path(p) for p in sources], work)
        signature = ", ".join(f"{p['name']}: i32" for p in params)
        generated = (
            f"package {package}\n\n"
            f"@(export)\n"
            f"{symbol} :: proc \"c\" ({signature}) -> i32 {{\n"
            + body
            + ("" if body.endswith("\n") else "\n")
            + "}\n"
        )
        (work / EXPORT_NAME).write_text(generated, encoding="utf-8")
        subprocess.run([
            tool, "build", str(work),
            "-build-mode:obj", "-no-entry-point", "-o:speed", "-out:" + str(output),
        ], check=True)


def main(argv):
    if len(argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    sources, request, output = argv[:-2], argv[-2], argv[-1]
    try:
        emit(sources, request, output)
    except subprocess.CalledProcessError as error:
        return error.returncode or 1
    except (OSError, ValueError) as error:
        print(f"odin_object: error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
