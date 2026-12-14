#!/usr/bin/env bash
set -euo pipefail
root=$(cd ../../../../.. && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
toolchain=+leanprover/lean4:v4.25.0

# Compile the definition checked by Lean, including its proof dependency report.
{
    cat "$root/examples/differential/obligation.lean"
    cat <<'LEAN'

-- A proof of release existence alone could omit order or multiplicity.
example (n : Nat) :
    (trace n).filter released = [Step.release n] ∧
    (trace n).getLast? = some (Step.release n) := releaseOnceLast n
#print axioms releaseOnceLast
LEAN
} > "$work/model.lean"
(
    cd "$work"
    report=$(lean "$toolchain" -c model.c model.lean) || { echo "$report" >&2; exit 1; }
    echo "$report"
    [[ "$report" == "'releaseOnceLast' depends on axioms: [propext]" ]]
    leanc "$toolchain" -o model model.c
)
# Rebuild the sidecar even for a reduced replay. Never depend on yesterday's binary.
python3 - "$root/scripts" "$work/model" "$@" <<'PYTHON'
import json
from pathlib import Path
import shlex
import sys
sys.path.insert(0, sys.argv[1])
import differential

counts = json.loads(sys.argv[3]) if len(sys.argv) > 3 else list(range(257))
if not isinstance(counts, list) or not counts:
    raise ValueError("expected a nonempty array of counts")
result = differential.replay(counts, lambda events: differential.execute(
    Path("output").resolve(), events, against=sys.argv[2]))
if result["status"] != "match":
    result["replay"] = shlex.join(["bash", "post.sh", json.dumps(result.get("reduced", counts))])
print(json.dumps(result))
sys.exit({"match": 0, "mismatch": 1, "inconclusive": 3}[result["status"]])
PYTHON
