#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# The sibling checkout step warms each sibling's stdenv before the store closes.
# Its `nix eval` asks for `.inputs.nixpkgs.legacyPackages.${system}`, but the step
# never defined `system`. Under `set -u` every expansion failed with
#
#   line 168: system: unbound variable
#
# and `|| sib_drv=""` swallowed the status, so the warm silently did nothing.
# Run 47419584907 printed that line once per sibling in every test job.
#
# This is a static assertion on the owning workflow: the step must derive the
# system before its first use, and both that derivation and the warm command must
# be lock-file read-only. No nix process and no network are needed.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="${repo_root}/.github/workflows/tests-matrix.yml"

python3 - "${workflow}" <<'PY'
import pathlib
import re
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
target = '      - name: "Check out sibling repositories"'
try:
    start = lines.index(target)
except ValueError:
    raise SystemExit(
        "cannot find the workflow step that checks out sibling repositories"
    )

end = len(lines)
for i in range(start + 1, len(lines)):
    if re.match(r'^      - ', lines[i]) or re.match(r'^  [a-z][a-z-]*:', lines[i]):
        end = i
        break
step = "\n".join(lines[start:end])

assignment = re.search(
    r'(?m)^\s*system="\$\(nix eval ([^)]*)\)"\s*$',
    step,
)
if not assignment:
    raise SystemExit(
        "the sibling checkout step does not define system before warming a "
        "sibling stdenv; under `set -u` the warm fails with 'system: unbound variable'"
    )
flags = assignment.group(1)
if '--no-write-lock-file' not in flags:
    raise SystemExit(
        "the sibling system evaluation is not lock-file read-only; add --no-write-lock-file"
    )
if '--impure' not in flags or 'builtins.currentSystem' not in flags:
    raise SystemExit(
        "the sibling system evaluation does not read builtins.currentSystem with --impure"
    )

first_use = step.find("${system}")
if first_use == -1:
    raise SystemExit("the sibling checkout step never uses ${system}")
if assignment.start() > first_use:
    raise SystemExit(
        "the sibling checkout step uses ${system} before defining it; the warm "
        "would fail with 'system: unbound variable'"
    )

# The warm command itself spans a backslash continuation. Join the shell's
# logical lines so the read-only flag on the first physical line is checked with
# the expression on the second.
logical = re.sub(r'\\\n[ \t]*', ' ', step)
warm = [line for line in logical.splitlines()
        if 'legacyPackages.${system}.stdenv.drvPath' in line]
if not warm:
    raise SystemExit(
        "the sibling checkout step no longer warms a sibling stdenv through "
        "legacyPackages.${system}; the regression this test guards has moved"
    )
for line in warm:
    if 'nix eval' not in line:
        raise SystemExit("the sibling stdenv warm is not a nix eval")
    if '--no-write-lock-file' not in line:
        raise SystemExit(
            "the sibling stdenv warm is not lock-file read-only; add --no-write-lock-file"
        )

print("PASS sibling warm defines the system before use and evaluates lock-file read-only")
PY
