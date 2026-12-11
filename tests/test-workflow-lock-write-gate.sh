#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# The workflow's static gate is the layer that refuses a bare
# `nix flake update`/`nix flake lock` or a `cp ... flake.lock` before any test
# job runs. It lives inside the YAML, so until now only a real workflow run
# exercised it.
#
# Run 47405781670's workflow ran a bare `nix flake update` in the drift job,
# which rewrites the tracked flake.lock. This test extracts the owning gate from
# the workflow and drives it against synthetic workflow files, so a regression
# in the gate fails here instead of after a lock write in CI. No nix process and
# no network are needed: the assertion is on the gate's own detection.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="${repo_root}/.github/workflows/tests-matrix.yml"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

gate="${tmp_dir}/gate.py"
python3 - "${workflow}" "${gate}" <<'PY'
import pathlib
import re
import sys
import textwrap

workflow, out = map(pathlib.Path, sys.argv[1:3])
lines = workflow.read_text().splitlines()
target = '      - name: "The flake check gates every test job"'
try:
    start = lines.index(target)
except ValueError:
    raise SystemExit(
        "cannot find the workflow lock-write gate step in .github/workflows/tests-matrix.yml"
    )


def is_boundary(line):
    return line.startswith('      - name:') or re.match(r'^  [a-z][a-z-]*:', line)


run_at = None
for i in range(start + 1, len(lines)):
    if lines[i] == '        run: |':
        run_at = i
        break
    if is_boundary(lines[i]):
        break
if run_at is None:
    raise SystemExit("cannot find the run block of the workflow lock-write gate")

heredoc_start = None
for i in range(run_at + 1, len(lines)):
    if lines[i].strip() == "python3 - <<'CHECK'":
        heredoc_start = i
        break
    if is_boundary(lines[i]):
        break
if heredoc_start is None:
    raise SystemExit("cannot find the Python gate in the workflow lock-write step")

heredoc_end = None
for i in range(heredoc_start + 1, len(lines)):
    if lines[i].strip() == 'CHECK':
        heredoc_end = i
        break
if heredoc_end is None:
    raise SystemExit("cannot find the end of the Python gate")

out.write_text(textwrap.dedent('\n'.join(lines[heredoc_start + 1:heredoc_end])) + '\n')
PY

# THE ACTUAL DRIFT JOB IS THE SUBJECT, NOT ONLY THE GATE.
#
# Runs 46283692086 and 46285579081 failed after the drift job's "Refresh the
# pins" step ran a bare `nix flake update`, rewriting the tracked flake.lock,
# and the next step evaluated that rewritten file. The gate above refuses such
# a command, but a future edit could keep the scratch update and drop
# `--reference-lock-file`: the job would then evaluate the committed pins and
# report no drift. Assert both halves on the owning workflow itself.
python3 - "${workflow}" <<'PY'
import pathlib
import re
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
try:
    start = lines.index("  flake-drift:")
except ValueError:
    raise SystemExit("workflow has no flake-drift job")
end = len(lines)
for i in range(start + 1, len(lines)):
    if re.match(r"^  [A-Za-z0-9_-]+:\s*$", lines[i]):
        end = i
        break
job = lines[start:end]

steps = {}
name = None
for line in job:
    match = re.match(r'^      - name: "(.*)"\s*$', line)
    if match:
        name = match.group(1)
        steps[name] = []
    elif name is not None:
        steps[name].append(line)


def step(label):
    if label not in steps:
        raise SystemExit(f'flake-drift has no step named "{label}"')
    return "\n".join(steps[label])


refresh = step("Refresh the pins")
evaluate = step("Evaluate against today's fleet")

if not re.search(r"\bnix\s+flake\s+update\b", refresh):
    raise SystemExit("flake-drift's Refresh the pins step does not run nix flake update")
if "--output-lock-file" not in refresh:
    raise SystemExit(
        "flake-drift's Refresh the pins step writes the tracked lock; "
        "--output-lock-file is missing"
    )
if not re.search(r"\bnix\s+flake\s+check\b", evaluate):
    raise SystemExit("flake-drift's Evaluate step does not run nix flake check")
if "--no-write-lock-file" not in evaluate:
    raise SystemExit("flake-drift's Evaluate step is not lock-file read-only")
if "--reference-lock-file" not in evaluate:
    raise SystemExit("flake-drift's Evaluate step does not use today's scratch lock")

# Resolve the simple shell assignments in this job so the two paths can be
# compared without hard-coding the scratch filename.
job_text = "\n".join(job)
variables = dict(
    re.findall(r'(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)="([^"]*)"', job_text)
)


def resolve(value):
    for _ in range(10):
        expanded = re.sub(
            r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}",
            lambda match: variables.get(match.group(1), match.group(0)),
            value,
        )
        if expanded == value:
            break
        value = expanded
    return value


def target(flag, text):
    match = re.search(
        flag + r"(?:=|\s+)(?:\"([^\"]+)\"|'([^']+)'|([^\s;\\]+))", text
    )
    if not match:
        raise SystemExit(f"{flag} has no path")
    return next(group for group in match.groups() if group)


refresh_target = resolve(target("--output-lock-file", refresh))
reference_target = resolve(target("--reference-lock-file", evaluate))


def tracked(path):
    return path == "flake.lock" or path.endswith("/flake.lock")


if tracked(refresh_target):
    raise SystemExit(f"flake-drift writes the tracked lock: {refresh_target}")
if tracked(reference_target):
    raise SystemExit(f"flake-drift reads the tracked lock: {reference_target}")
if refresh_target != reference_target:
    raise SystemExit(
        "flake-drift evaluates a different lock than it refreshed: "
        f"{reference_target!r} != {refresh_target!r}"
    )
print(
    "PASS drift-lock-readonly: "
    f"{refresh_target} refreshed and referenced, tracked flake.lock untouched"
)

# THE COMMITTED-PINS GATE IS THE OTHER HALF.
#
# Run 46283692086's drift job evaluated the lock its previous step had
# rewritten. The fix made both `nix flake check` calls read-only; assert the
# same on the flake-check job so a future edit cannot drop the flag there while
# the drift test still guards only its own step.
try:
    check_start = lines.index("  flake-check:")
except ValueError:
    raise SystemExit("workflow has no flake-check job")
check_end = len(lines)
for i in range(check_start + 1, len(lines)):
    if re.match(r"^  [A-Za-z0-9_-]+:\s*$", lines[i]):
        check_end = i
        break
check_steps = {}
name = None
for line in lines[check_start:check_end]:
    match = re.match(r'^      - name: "(.*)"\s*$', line)
    if match:
        name = match.group(1)
        check_steps[name] = []
    elif name is not None:
        check_steps[name].append(line)

committed = "\n".join(check_steps.get("Check flake outputs (committed pins)", []))
if not committed:
    raise SystemExit('flake-check has no "Check flake outputs (committed pins)" step')
if not re.search(r"\bnix\s+flake\s+check\b", committed):
    raise SystemExit("flake-check's committed-pins step does not run nix flake check")
if "--no-write-lock-file" not in committed:
    raise SystemExit(
        "flake-check's committed-pins step is not lock-file read-only; "
        "a warm-cache evaluation could rewrite flake.lock"
    )
print("PASS committed-pins-lock-readonly: flake-check evaluates with --no-write-lock-file")
PY

workspace="${tmp_dir}/workspace"
mkdir -p "${workspace}/.github/workflows"

write_workflow() {
  local extra="$1"
  cat >"${workspace}/.github/workflows/tests-matrix.yml" <<EOF
name: "Tests (matrix)"
on:
  push:
    branches:
      - main
jobs:
  workflow-structure:
    runs-on: ubuntu-latest
  flake-check:
    needs: workflow-structure
    runs-on: ubuntu-latest
  flake-drift:
    needs: workflow-structure
    runs-on: ubuntu-latest
  list:
    needs: [flake-check, flake-drift]
    runs-on: ubuntu-latest
  test:
    needs: list
    runs-on: ubuntu-latest
    steps:
${extra}
EOF
}

run_gate() {
  local label="$1" expected="$2" needle="${3:-}"
  local rc
  set +e
  ( cd "${workspace}" && python3 "${gate}" ) >"${tmp_dir}/output" 2>&1
  rc=$?
  set -e
  if [[ "${expected}" == pass ]]; then
    if (( rc != 0 )); then
      echo "FAIL workflow-lock-gate ${label}: expected PASS, got exit ${rc}" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -q '^PASS FLAKE-GATE' "${tmp_dir}/output" || {
      echo "FAIL workflow-lock-gate ${label}: no PASS FLAKE-GATE line" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
  else
    if (( rc == 0 )); then
      echo "FAIL workflow-lock-gate ${label}: lock write was not detected" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -q 'FAIL FLAKE-GATE' "${tmp_dir}/output" || {
      echo "FAIL workflow-lock-gate ${label}: failure did not come from the lock gate" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
    if [[ -n "${needle}" ]] && ! grep -qF -- "${needle}" "${tmp_dir}/output"; then
      echo "FAIL workflow-lock-gate ${label}: gate did not report '${needle}'" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
  fi
}

write_workflow '      - run: echo safe'
run_gate "clean workflow" pass

write_workflow '      - run: |
          nix flake update'
run_gate "bare nix flake update" fail "writes the tracked lock"

write_workflow '      - run: |
          nix flake lock'
run_gate "bare nix flake lock" fail "writes the tracked lock"

# A wrapper before the command does not make the write read-only. These are the
# spellings that slipped past the first line-start-only gate.
write_workflow '      - run: |
          sudo nix flake update'
run_gate "sudo nix flake update" fail "writes the tracked lock"

write_workflow '      - run: |
          env NIX_CONFIG="experimental-features = nix-command flakes" nix flake lock'
run_gate "env-prefixed nix flake lock" fail "writes the tracked lock"

write_workflow '      - run: |
          /nix/var/nix/profiles/default/bin/nix flake update'
run_gate "absolute-path nix flake update" fail "writes the tracked lock"

write_workflow '      - run: |
          nix flake update --output-lock-file "${RUNNER_TEMP}/flake-today.lock"'
run_gate "scratch output lock" pass

write_workflow '      - run: |
          nix flake lock --output-lock-file "${RUNNER_TEMP}/flake-today.lock"'
run_gate "scratch output lock on flake lock" pass

# A CHECK IS NOT EXEMPT. With a stale or absent lock it refreshes the tracked
# file from the warm cache, which is what made run 46283692086 evaluate a lock
# its previous step had just rewritten. Both gate jobs must be read-only.
write_workflow '      - run: |
          nix flake check --no-build'
run_gate "bare nix flake check" fail "can refresh the tracked lock"

write_workflow '      - run: |
          nix flake check --no-write-lock-file --no-build'
run_gate "read-only nix flake check" pass

write_workflow '      - run: |
          nix flake check --output-lock-file "${RUNNER_TEMP}/flake-today.lock" --no-build'
run_gate "scratch output lock on flake check" pass

write_workflow '      - run: |
          nix flake check --output-lock-file flake.lock --no-build'
run_gate "flake check with a tracked output lock" fail "can refresh the tracked lock"

# `nix flake update/lock` rejects --no-write-lock-file, so it is not an
# equivalent read-only spelling for those subcommands.
write_workflow '      - run: |
          nix flake update --no-write-lock-file'
run_gate "unsupported read-only flag on update" fail "writes the tracked lock"

# The flag is not enough: an output path that resolves to the tracked lock is
# still a write of flake.lock.
write_workflow '      - run: |
          nix flake update --output-lock-file flake.lock'
run_gate "output lock named flake.lock" fail "points at the tracked"

write_workflow '      - run: |
          nix flake update --output-lock-file=./flake.lock'
run_gate "output lock path ending in flake.lock" fail "points at the tracked"

# A path input override is the evaluation that can refresh the tracked lock
# from a warm cache while the network is closed. Both spellings must carry the
# read-only flag, or redirect the write to scratch for update/lock.
write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" .#check'
run_gate "path override without the read-only flag" fail "path input override"

write_workflow '      - run: |
          nix build --override-input=child "path:${RUNNER_TEMP}/child" .#check'
run_gate "equals-spelling path override without the read-only flag" fail "path input override"

# A SHELL COMMAND CAN SPAN PHYSICAL LINES. The shell joins these with the
# trailing backslash, so Nix receives one command with the override; the gate
# must see the same command, not two lines each missing one half of it.
write_workflow '      - run: |
          nix eval \
            --override-input child "path:${RUNNER_TEMP}/child" \
            .#check'
run_gate "path override split across continuation lines" fail "path input override"

write_workflow '      - run: |
          nix eval \
            --no-write-lock-file \
            --override-input child "path:${RUNNER_TEMP}/child" \
            .#check'
run_gate "read-only path override split across continuation lines" pass

# THE OUTPUT-LOCK SPELLING IS NOT A READ-ONLY PASSPORT BY ITSELF. A path
# override can redirect the write to the tracked lock with
# `--output-lock-file flake.lock`, so the gate must validate the target instead
# of accepting the flag's presence.
write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" --output-lock-file flake.lock .#check'
run_gate "path override with a tracked output lock" fail "points at the tracked"

write_workflow '      - run: |
          nix build --override-input=child "path:${RUNNER_TEMP}/child" --output-lock-file=./flake.lock .#check'
run_gate "equals-spelling path override with a tracked output lock" fail "points at the tracked"

write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" --output-lock-file "${RUNNER_TEMP}/flake-today.lock" .#check'
run_gate "path override with a scratch output lock" pass

write_workflow '      - run: |
          nix eval --no-write-lock-file --override-input child "path:${RUNNER_TEMP}/child" .#check'
run_gate "path override with the read-only flag" pass

write_workflow '      - run: |
          nix run --no-write-lock-file --override-input=child "path:${RUNNER_TEMP}/child" .#check'
run_gate "equals-spelling path override with the read-only flag" pass

# A COMMENT IS NOT A FLAG. A trailing `# ... --no-write-lock-file` documents the
# rule but the command the shell runs does not carry it, so the lock can still
# be refreshed from the warm cache.
write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" .#check # add --no-write-lock-file'
run_gate "path override with the read-only flag only in a comment" fail "path input override"

# The other direction: a comment naming the tracked lock does not redirect the
# scratch write, so the command must still pass.
write_workflow '      - run: |
          nix flake update --output-lock-file "${RUNNER_TEMP}/flake-today.lock" # not flake.lock'
run_gate "scratch lock with a tracked path only in a comment" pass

write_workflow '      - run: |
          nix flake update --override-input child "path:${RUNNER_TEMP}/child" --output-lock-file "${RUNNER_TEMP}/flake-today.lock"'
run_gate "path override on flake update with a scratch lock" pass

# THE COPY COMMAND CAN BE WRAPPED TOO. `cp` is not special: sudo, command,
# env, and an absolute path all reach the same binary, and each one writes the
# tracked lock when the destination is a checkout.
write_workflow '      - run: |
          cp flake.lock ../network-sibling/flake.lock'
run_gate "lock copy into a sibling" fail "copying a lock"

write_workflow '      - run: |
          cp \
            flake.lock ../network-sibling/flake.lock'
run_gate "lock copy split across continuation lines" fail "copying a lock"

write_workflow '      - run: |
          sudo cp flake.lock ../network-sibling/flake.lock'
run_gate "sudo-prefixed lock copy into a sibling" fail "copying a lock"

write_workflow '      - run: |
          env -i /bin/cp flake.lock ../network-sibling/flake.lock'
run_gate "env-and-absolute-path lock copy into a sibling" fail "copying a lock"

write_workflow '      - run: |
          command /usr/bin/cp flake.lock ../network-sibling/flake.lock'
run_gate "command-and-absolute-path lock copy into a sibling" fail "copying a lock"

# A FLAG ON A NEIGHBOURING COMMAND IS NOT A FLAG ON THIS ONE. The gate scanned
# the whole logical line, so `;` or `&&` let a second command donate the
# read-only spelling (or a scratch output-lock target) to an override command
# that did not carry it. The shell runs those as separate commands; the gate has
# to judge them separately too.
write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" .#check; echo --no-write-lock-file'
run_gate "path override with the read-only flag on a following command" fail "path input override"

write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" .#check && nix eval --no-write-lock-file .#other'
run_gate "path override with the read-only flag after &&" fail "path input override"

write_workflow '      - run: |
          nix eval --override-input child "path:${RUNNER_TEMP}/child" .#check; nix eval --output-lock-file "${RUNNER_TEMP}/flake-today.lock" .#other'
run_gate "path override with a scratch output lock on a following command" fail "path input override"

write_workflow '      - run: |
          nix flake update; nix eval --output-lock-file "${RUNNER_TEMP}/flake-today.lock" .#other'
run_gate "flake update with a scratch output lock on a following command" fail "writes the tracked lock"

write_workflow '      - run: |
          nix flake update --output-lock-file "${RUNNER_TEMP}/flake-today.lock"; nix flake lock'
run_gate "second flake lock does not inherit the first command scratch lock" fail "writes the tracked lock"

echo "PASS workflow lock-write gate rejects bare flake update/lock/check, unlockable path overrides, cross-command flag donation, and lock copies"
