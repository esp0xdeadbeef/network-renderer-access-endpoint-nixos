#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# THE SIBLING TREE IS THE SUBJECT, NOT ONLY THE GUARD'S OWN REPOSITORY.
#
# The guard's git branch lists `git ls-files` in each repository it judges. The
# previous spelling put the `cd` around only the file list, so ripgrep received
# repository-relative paths but ran in the caller's working directory. A sibling
# leak was therefore invisible unless the same relative path happened to exist
# in the guard's own checkout:
#
#   run 46199602798: network-labs@14d096ab carried the private name in
#   scripts/controlled-document-language.sh, but the scan searched the renderer's
#   scripts/ and reported no hit. The same commit failed in CI, where the old
#   guard searched the pinned checkout by absolute path.
#
# This test builds a scratch workspace with a TRACKED sibling leak, assembled at
# runtime so this file never spells the literal it forbids, and requires the
# guard to report it. It also keeps the published-tree boundary: an untracked
# file is not published and must not be reported.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
guard="${repo_root}/tests/FS-310-HDS-030-SDS-010-SMS-110-no-private-mirror-reference.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

main="${tmp_dir}/network-main"
sibling="${tmp_dir}/network-sibling"

init_repo() {
  local repo="$1"
  mkdir -p "${repo}"
  git -C "${repo}" init -q
  git -C "${repo}" config user.email "no-private-scan-test@example.invalid"
  git -C "${repo}" config user.name "no-private scan test"
}

init_repo "${main}"
printf '%s\n' 'clean public tree' >"${main}/README.md"
git -C "${main}" add README.md
git -C "${main}" commit -qm "clean main"

init_repo "${sibling}"
printf '%s\n' 'clean public tree' >"${sibling}/README.md"
git -C "${sibling}" add README.md
git -C "${sibling}" commit -qm "clean sibling"

private="$(printf '%s-%s' network codex-agent)"

printf '%s\n' "${private}" >"${sibling}/leak.txt"
git -C "${sibling}" add leak.txt
git -C "${sibling}" commit -qm "tracked sibling leak"

run_guard() {
  local out="$1"
  set +e
  SMS_TEST_REPO_ROOT="${main}" NETWORK_WORKSPACE_ROOT="${tmp_dir}" \
    bash "${guard}" >"${out}" 2>&1
  local rc=$?
  set -e
  return "${rc}"
}

if run_guard "${tmp_dir}/tracked.out"; then
  echo "FAIL no-private-scan tracked: the guard did not report a tracked sibling leak" >&2
  sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
  exit 1
fi
grep -qF 'PRIVATE_REFERENCE: network-sibling/leak.txt' "${tmp_dir}/tracked.out" || {
  echo "FAIL no-private-scan tracked: the hit was not attributed to the sibling" >&2
  sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
  exit 1
}
grep -qE '^FAIL no-private-mirror-reference: 1 private-name' "${tmp_dir}/tracked.out" || {
  echo "FAIL no-private-scan tracked: the guard did not count exactly one hit" >&2
  sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
  exit 1
}

git -C "${sibling}" rm -q leak.txt
git -C "${sibling}" commit -qm "drop the tracked leak"

if ! run_guard "${tmp_dir}/clean.out"; then
  echo "FAIL no-private-scan clean: the guard rejected a clean sibling" >&2
  sed 's/^/  /' "${tmp_dir}/clean.out" >&2
  exit 1
fi
grep -qE '^PASS no-private-mirror-reference:' "${tmp_dir}/clean.out" || {
  echo "FAIL no-private-scan clean: no PASS line" >&2
  sed 's/^/  /' "${tmp_dir}/clean.out" >&2
  exit 1
}

# The published tree is tracked. An untracked scratch file must not turn the
# guard red, or a developer's local note would be reported as a CI violation.
printf '%s\n' "${private}" >"${sibling}/untracked.txt"
if ! run_guard "${tmp_dir}/untracked.out"; then
  echo "FAIL no-private-scan untracked: an unpublished file was reported" >&2
  sed 's/^/  /' "${tmp_dir}/untracked.out" >&2
  exit 1
fi
grep -qE '^PASS no-private-mirror-reference:' "${tmp_dir}/untracked.out" || {
  echo "FAIL no-private-scan untracked: no PASS line" >&2
  sed 's/^/  /' "${tmp_dir}/untracked.out" >&2
  exit 1
}

echo "PASS no-private-scan: a tracked sibling leak is reported, an untracked file is not"
