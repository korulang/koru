"""Judge one chain in ordinary code and under test-time substitution."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

source = Path("input.kz").read_text()
declarations, _, _ = source.partition("~pub tor probeExplicit")
_, body = source.split("~test(explicit release once) {", 1)
mocks, chain = body.split("    ~acquire(n:", 1)
call, release = ("~acquire(n:" + chain.splitlines()[0]).rsplit(" |> ", 1)
if release != "release(n: r)" or not declarations or not mocks.strip():
    raise ValueError("expected the direct explicit cleanup fixture")


def check(work, program, flags, expected):
    (work / "input.kz").write_text(program)
    run = subprocess.run(["koruc", "--deep-check", "input.kz", *flags],
                         cwd=work, capture_output=True, text=True, timeout=120)
    log = run.stdout + run.stderr
    if expected is None:
        valid = run.returncode == 0 and "Deep check passed" in log
    else:
        valid = (run.returncode > 0 and "error[KORU030]" in log and expected in log
                 and "panic:" not in log and "SIGABRT" not in log)
    if not valid:
        raise SystemExit(f"Expected {expected or 'acceptance'} with {flags}\n{program}\n{log}")


with TemporaryDirectory() as tmp:
    for disabled in (False, True):
        flags = ["--auto-discharge=disable"] if disabled else []
        for count in range(3):
            expected = None
            if count == 0 and disabled:
                expected = "was not discharged. Call: input:release"
            if count == 2:
                expected = "Use-after-discharge: binding 'r' was already discharged"
            invocation = call + (" |> " + release) * count
            check(Path(tmp), declarations + invocation + "\n", flags, expected)
            check(Path(tmp), declarations + "~test(cleanup) {" + mocks
                  + "    " + invocation + "\n}\n", flags, expected)
            print(f"disabled={disabled} releases={count} both {expected or 'accepted'}")
