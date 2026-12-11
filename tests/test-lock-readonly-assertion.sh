#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# The post-run `Assert no test rewrote a flake.lock` step is the gate that makes
# the path-input-override rule observable. It lives in the workflow YAML, so the
# only thing exercising it until now was a real CI run.
#
# Two spellings of a lock write were invisible to that gate:
#
#   * `git diff -- flake.lock` compares the worktree with the INDEX, so a test
#     that staged a rewritten lock was reported as clean;
#   * `git ls-files --others --exclude-standard` omits ignored files, and three
#     repositories in this fleet gitignore flake.lock at some revisions, so a
#     lock generated in such a sibling checkout was reported as clean too.
#
# This extracts the step from the owning workflow and runs it against scratch
# git checkouts. No nix process and no network are needed: the assertion is
# about git state, which is the layer that owns the check.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="${repo_root}/.github/workflows/tests-matrix.yml"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

check="${tmp_dir}/check-lock.sh"
python3 - "${workflow}" "${check}" <<'PY'
import pathlib
import re
import sys
import textwrap

workflow, out = map(pathlib.Path, sys.argv[1:3])
lines = workflow.read_text().splitlines()
target = '      - name: "Assert no test rewrote a flake.lock"'
try:
    start = lines.index(target)
except ValueError:
    raise SystemExit(
        "cannot find the post-run flake.lock assertion in "
        ".github/workflows/tests-matrix.yml"
    )

# LINE PARSE, NOT A REGEX OVER THE FILE. The previous pattern combined a lazy
# `.*?` with an end-of-input lookahead, which backtracks exponentially as the
# workflow grows; it hung this test instead of failing it.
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
    raise SystemExit(
        "cannot find the run block of the post-run flake.lock assertion in "
        ".github/workflows/tests-matrix.yml"
    )

end = len(lines)
for i in range(run_at + 1, len(lines)):
    if is_boundary(lines[i]):
        end = i
        break
out.write_text(textwrap.dedent("\n".join(lines[run_at + 1:end])) + "\n")
PY

workspace="${tmp_dir}/workspace"
main="${workspace}/network-main"
sibling="${workspace}/network-sibling"

reset_repos() {
  rm -rf "${workspace}"
  mkdir -p "${main}" "${sibling}"
  local repo
  for repo in "${main}" "${sibling}"; do
    git -C "${repo}" init -q
    git -C "${repo}" config user.email "lock-readonly-test@example.invalid"
    git -C "${repo}" config user.name "lock-readonly test"
  done
  printf '%s\n' '{"nodes":{}}' >"${main}/flake.lock"
  mkdir -p "${main}/tests/fixtures/nested"
  printf '%s\n' '{"nodes":{"nested":{}}}' >"${main}/tests/fixtures/nested/flake.lock"
  git -C "${main}" add flake.lock tests/fixtures/nested/flake.lock
  git -C "${main}" commit -qm "tracked locks"
  printf '%s\n' 'flake.lock' >"${sibling}/.gitignore"
  git -C "${sibling}" add .gitignore
  git -C "${sibling}" commit -qm "ignore lock"
}

run_check() {
  local label="$1" expected="$2"
  local rc
  set +e
  GITHUB_WORKSPACE="${main}" bash "${check}" >"${tmp_dir}/output" 2>&1
  rc=$?
  set -e
  if [[ "${expected}" == pass ]]; then
    if (( rc != 0 )); then
      echo "FAIL lock-readonly ${label}: expected PASS, got exit ${rc}" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -q '^PASS LOCK-READONLY' "${tmp_dir}/output" || {
      echo "FAIL lock-readonly ${label}: no PASS LOCK-READONLY line" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
  else
    if (( rc == 0 )); then
      echo "FAIL lock-readonly ${label}: lock write was not detected" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -q 'a test wrote flake.lock' "${tmp_dir}/output" || {
      echo "FAIL lock-readonly ${label}: failure did not come from the lock assertion" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
  fi
}

reset_repos
run_check "clean checkouts" pass

printf '%s\n' '{"nodes":{"worktree":{}}}' >"${main}/flake.lock"
run_check "unstaged tracked lock" fail
git -C "${main}" checkout -q HEAD -- flake.lock

printf '%s\n' '{"nodes":{"staged":{}}}' >"${main}/flake.lock"
git -C "${main}" add flake.lock
run_check "staged tracked lock" fail
git -C "${main}" reset -q HEAD -- flake.lock
git -C "${main}" checkout -q HEAD -- flake.lock

# A fixture flake is a flake too. A root-only pathspec misses a lock written
# beside a nested flake, which is exactly where an override-input path can point.
printf '%s\n' '{"nodes":{"nested-worktree":{}}}' >"${main}/tests/fixtures/nested/flake.lock"
run_check "nested tracked lock" fail
git -C "${main}" checkout -q HEAD -- tests/fixtures/nested/flake.lock

printf '%s\n' '{"nodes":{"ignored":{}}}' >"${sibling}/flake.lock"
run_check "untracked ignored sibling lock" fail
rm -f "${sibling}/flake.lock"

mkdir -p "${sibling}/tests/fixtures/nested"
printf '%s\n' '{"nodes":{"ignored-nested":{}}}' >"${sibling}/tests/fixtures/nested/flake.lock"
run_check "untracked ignored nested sibling lock" fail
rm -f "${sibling}/tests/fixtures/nested/flake.lock"

run_check "clean checkouts after recovery" pass

echo "PASS lock-readonly assertion rejects staged and ignored lock writes"
