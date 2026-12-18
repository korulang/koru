import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRATCH = Path(__file__).resolve().parent
TMP = Path(tempfile.gettempdir())
PROVIDER = SCRATCH / "providers.py"
sys.path.insert(0, str(SCRATCH))
import providers  # noqa: E402


def request_file(work, symbol, body, params=None, result="i32"):
    request = {
        "symbol": symbol,
        "variant": "bend",
        "params": params if params is not None else [{"name": "value", "type": "i32"}],
        "result": result,
        "body": body,
    }
    path = work / "request.json"
    path.write_text(json.dumps(request))
    return path


def run_provider(work, symbol, body, params=None, result="i32"):
    request = request_file(work, symbol, body, params, result)
    output = work / "object.o"
    env = dict(os.environ, TMPDIR=str(TMP))
    return subprocess.run(
        [sys.executable, str(PROVIDER), "bend", str(request), str(output)],
        cwd=work, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE), output


def build_and_run(work, symbol, body, cases):
    proc, obj = run_provider(work, symbol, body)
    if proc.returncode != 0:
        raise AssertionError(proc.stderr)
    harness = work / "harness.c"
    checks = "\n".join(
        f'  if ({symbol}({x}) != {y}) {{ printf("bad {x}: %d\\n", {symbol}({x})); return 1; }}'
        for x, y in cases)
    harness.write_text(f"""#include <stdint.h>
#include <stdio.h>
extern int32_t {symbol}(int32_t value);
int main(void) {{
{checks}
  return 0;
}}
""")
    subprocess.run(["cc", "-O2", str(harness), str(obj), "-o", str(work / "harness")],
                   check=True, cwd=work)
    subprocess.run([str(work / "harness")], check=True, cwd=work)
    return obj


class BendAdapterTests(unittest.TestCase):
    def test_inversion_uses_live_runtime_arguments(self):
        with tempfile.TemporaryDirectory(dir=TMP) as td:
            obj = build_and_run(Path(td), "bend_test_invert", "(255 - value : U32)",
                                [(0, 255), (1, 254), (7, 248), (128, 127), (255, 0)])
            symbols = subprocess.check_output(["nm", "-u", str(obj)], text=True)
            for forbidden in ("fork", "exec", "posix_spawn", "system", "popen"):
                self.assertNotIn(forbidden, symbols)

    def test_distinct_simple_operation(self):
        with tempfile.TemporaryDirectory(dir=TMP) as td:
            build_and_run(Path(td), "bend_test_triple", "(value * 3 : U32)",
                          [(0, 0), (7, 21), (128, 384), (255, 765)])

    def test_recursive_or_runtime_shape_rejected(self):
        with tempfile.TemporaryDirectory(dir=TMP) as td:
            proc, obj = run_provider(Path(td), "bend_test_pow", "U32.pow(value, 3n)")
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("expected exactly one scalar spin spin_0", proc.stderr)
            self.assertFalse(obj.exists())

    def test_non_unary_scalar_contract_rejected(self):
        with tempfile.TemporaryDirectory(dir=TMP) as td:
            params = [{"name": "left", "type": "i32"}, {"name": "right", "type": "i32"}]
            proc, obj = run_provider(Path(td), "bend_test_add2", "(left + right : U32)", params)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("expected one i32 argument and an i32 result", proc.stderr)
            self.assertFalse(obj.exists())

    def test_structural_drift_is_caught(self):
        with tempfile.TemporaryDirectory(dir=TMP) as td:
            work = Path(td)
            providers.bend(work, "(255 - value : U32)", "value")
            generated = (work / "Pixel.c").read_text()
            providers.validate_generated_c(generated, "value")
            abi_drift = generated.replace(
                "INLINE Term spin_0(Env e, THR Term* o, u32 r0)",
                "INLINE Term spin_0(Env e, THR Term* o, Term r0)", 1)
            with self.assertRaisesRegex(providers.BendShapeError, "pinned INLINE u32 unary ABI"):
                providers.validate_generated_c(abi_drift, "value")
            heap_drift = generated.replace(
                "    v_1 = U32_BIN(255ull, -, value_0);",
                "    u32 x_0 = heap_alloc(e, 0);\n    v_1 = U32_BIN(255ull, -, value_0);", 1)
            with self.assertRaisesRegex(providers.BendShapeError, "unsupported intermediate expression"):
                providers.validate_generated_c(heap_drift, "value")


if __name__ == "__main__":
    unittest.main(verbosity=2)
