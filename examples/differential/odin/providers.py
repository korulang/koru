"""Example-only object providers for a pure byte operation on a Koru i32."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

FSTAR = os.getenv("FSTAR", "fstar.exe")
BEND = os.getenv("BEND") or shutil.which("bend") or Path.home() / ".bend/bin/bend"
BEND_VERSION = "bend 2.0.5"


class BendShapeError(ValueError):
    pass


def definition(body):
    return r"""module Pixel
module U = FStar.UInt32
let invert (value:U.t{U.v value <= 255}) : y:U.t{U.v y <= 255 /\ U.v y + U.v value == 255} =
  """ + body + r"""
let roundtrip (x:U.t{U.v x <= 255}) : Lemma (invert (invert x) == x) = ()
"""


def fstar(work, body):
    (work / "Pixel.fst").write_text(definition(body))
    subprocess.run([FSTAR, "--cache_checked_modules", "Pixel.fst"], cwd=work, check=True)
    subprocess.run([FSTAR, "--codegen", "C", "--custard_entry", "Pixel.invert", "Pixel.fst"],
                   cwd=work, check=True)
    return '#include "Custard.c"', "return Pixel_invert(value);"


def split_top_level(text):
    parts = []
    start = 0
    depth = 0
    for at, char in enumerate(text):
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth < 0:
                raise BendShapeError("unbalanced generated scalar expression")
        elif char == "," and depth == 0:
            parts.append(text[start:at])
            start = at + 1
    if depth != 0:
        raise BendShapeError("unbalanced generated scalar expression")
    parts.append(text[start:])
    return parts


def valid_u32_expression(expr, variables):
    expr = expr.strip()
    if re.fullmatch(r"(?:0|[1-9][0-9]*)(?:ull)?", expr):
        return True
    if expr in variables:
        return True
    prefix = "U32_BIN("
    if expr.startswith(prefix) and expr.endswith(")"):
        parts = split_top_level(expr[len(prefix):-1])
        if len(parts) != 3 or parts[1].strip() not in {"+", "-", "*", "&", "|", "^"}:
            return False
        return (valid_u32_expression(parts[0], variables)
                and valid_u32_expression(parts[2], variables))
    neg_prefix = "((u64)~(u32)("
    if expr.startswith(neg_prefix) and expr.endswith("))"):
        return valid_u32_expression(expr[len(neg_prefix):-2], variables)
    return False


def validate_spin_body(body, param):
    lines = body.splitlines()
    if len(lines) < 9:
        raise BendShapeError("emitted scalar spin is too short")
    if lines[0] != "  u32 wpoll = 0;":
        raise BendShapeError("emitted scalar spin lost its polling prelude")
    output = re.fullmatch(r"  u32 (v_[0-9]+) = 0;", lines[1])
    if output is None:
        raise BendShapeError("emitted scalar spin does not initialize one u32 output")
    output_name = output.group(1)
    if lines[2] != f"  u32 {param}_0 = r0;" or lines[3] != "  WL_SPIN":
        raise BendShapeError("emitted scalar spin does not pass one u32 argument directly")
    expected_tail = ["  break;", "  }", f"  o[0] = {output_name};", "  return 1;"]
    if lines[-4:] != expected_tail:
        raise BendShapeError("emitted scalar spin does not return one direct u32 output")
    interior = lines[4:-4]
    if not interior:
        raise BendShapeError("emitted scalar spin has no result assignment")
    variables = {param + "_0"}
    output_seen = False
    for at, line in enumerate(interior):
        if not line.startswith("    ") or line.strip() != line[4:]:
            raise BendShapeError("emitted scalar spin has unexpected control flow or indentation")
        statement = line[4:]
        declaration = re.fullmatch(r"u32 ([A-Za-z_][A-Za-z0-9_]*_[0-9]+) = (.+);", statement)
        assignment = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*_[0-9]+) = (.+);", statement)
        if declaration is not None:
            name, expr = declaration.groups()
            if name in variables or not valid_u32_expression(expr, variables):
                raise BendShapeError("emitted scalar spin contains an unsupported intermediate expression")
            variables.add(name)
            continue
        if assignment is not None:
            name, expr = assignment.groups()
            if (name != output_name or output_seen or at != len(interior) - 1
                    or not valid_u32_expression(expr, variables)):
                raise BendShapeError("emitted scalar spin contains an unsupported result expression")
            output_seen = True
            continue
        raise BendShapeError("emitted scalar spin contains a non-scalar statement")
    if not output_seen:
        raise BendShapeError("emitted scalar spin never assigns its output")


MAIN_KEEPALIVE = """  WL_CASE(FID_MAIN)
  {
    WL_OPEN
    u32 v_0 = 0;
    Term o_0[1];
    if (spin_0(e, o_0, 42ull) == 0) {
      return 0;
    }
    v_0 = o_0[0];
    r0 = v_0;
    WL_RETN(1);
  }}
"""


def validate_generated_c(generated, param):
    if not re.search(r"(?m)^#define MAIN_PURE 1$", generated):
        raise BendShapeError("Bend output is not a pure scalar program")
    if not re.search(r"(?m)^#define STAT_LEN 0$", generated):
        raise BendShapeError("Bend output carries static heap state")
    if not re.search(r"(?m)^#define BANGS\s+0$", generated):
        raise BendShapeError("Bend output contains parallel GPU work")
    declarations = re.findall(r"(?m)^.*\bTerm\s+(spin_[0-9]+)\s*\(\s*Env\s+e\s*,", generated)
    if declarations != ["spin_0"]:
        raise BendShapeError(f"expected exactly one scalar spin spin_0, got {declarations or 'none'}")
    spin = re.search(
        r"(?ms)^(INLINE|FAR) Term spin_0\(Env e, THR Term\* o([^)]*)\) \{\n(.*?)^\}$",
        generated)
    if spin is None:
        raise BendShapeError("scalar spin has an unexpected function boundary")
    storage, args, body = spin.groups()
    if storage != "INLINE" or args != ", u32 r0":
        raise BendShapeError("scalar spin does not have the pinned INLINE u32 unary ABI")
    validate_spin_body(body, param)
    if MAIN_KEEPALIVE not in generated:
        raise BendShapeError("generated main does not have the pinned one-call scalar keepalive")


def bend_environment():
    return dict(os.environ, BEND_NO_TELEMETRY="1")


def check_bend_version():
    result = subprocess.run([str(BEND), "--version"], env=bend_environment(),
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    version = result.stdout.strip()
    if result.returncode or version != BEND_VERSION:
        detail = version or result.stderr.strip() or f"exit {result.returncode}"
        raise ValueError(f"Bend adapter is pinned to {BEND_VERSION}; got {detail}")


def valid_bend_parameter(name):
    return re.fullmatch(r"[a-z][A-Za-z0-9_]*", name) is not None


def validate_body_source(body):
    if not body.strip() or "\n" in body or "\r" in body or "#" in body:
        raise ValueError("bend body must be one straight-line scalar expression line")


def bend(work, body, param="value"):
    # Bend 2.0.5 has no supported C embedding ABI: its C output is a program,
    # and every reusable generated symbol is static/internal. This adapter is
    # therefore pinned to the checked heapless unary-u32 fast path below.
    check_bend_version()
    validate_body_source(body)
    if not valid_bend_parameter(param):
        raise ValueError("bend parameter must be a simple lowercase Bend identifier")
    (work / "Pixel.bend").write_text(f"""import Base

def invert(+{param}: U32) -> U32:
  {body}

def main() -> U32:
  invert(42)
""")
    subprocess.run([str(BEND), "Pixel.bend", "-o", "Pixel.c"], cwd=work, check=True,
                   env=bend_environment())
    generated = (work / "Pixel.c").read_text()
    validate_generated_c(generated, param)
    return """#define main bend_pixel_main
#include "Pixel.c"
#undef main""", """Term out[1];
    if (!spin_0((Env){0}, out, value)) abort();
    if (out[0] > INT32_MAX) abort();
    return out[0];"""


def emit(target, request, output):
    job = json.loads(Path(request).read_text())
    if job["result"] != "i32" or len(job["params"]) != 1 or job["params"][0]["type"] != "i32":
        raise ValueError("expected one i32 argument and an i32 result")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if target == "bend":
            include, call = bend(work, job["body"], job["params"][0]["name"])
        elif target == "fstar":
            include, call = fstar(work, job["body"])
        else:
            raise ValueError(f"unknown provider target {target}")
        (work / "wrapper.c").write_text(f"""{include}
int32_t {job['symbol']}(int32_t value) {{
    if ((uint32_t)value > 255) abort();
    {call}
}}
""")
        subprocess.run(["cc", "-O2", "-c", "wrapper.c", "-o", Path(output).resolve()],
                       cwd=work, check=True)


if __name__ == "__main__":
    emit(*sys.argv[1:])
