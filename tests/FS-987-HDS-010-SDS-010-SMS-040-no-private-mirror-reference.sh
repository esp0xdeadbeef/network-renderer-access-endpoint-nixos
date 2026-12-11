#!/usr/bin/env bash
# GAMP-ID: FS-987-HDS-010-SDS-010-SMS-040
# GAMP-SCOPE: repository hygiene; no private-repository names in public trees
#
# A private repository's name must not appear in any public repository, in code,
# tests, generated rows, or spec files. The name is assembled at runtime so this
# guard never contains the literal it forbids.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
workspace_root="${NETWORK_WORKSPACE_ROOT:-$(cd "${repo_root}/.." && pwd)}"

# Every private repository name, assembled at runtime so this guard never
# contains the literal it forbids. The agent-mirror repository was the first;
# the site acceptance harness is private too and was missing from this list,
# which is how a public GAMP document came to cite it by name (measured
# 2026-11-21).
#
# THE GUARD IS NOT EXEMPT FROM ITS OWN RULE (FS-987-HDS-010-SDS-010-SMS-040:
# "The guard that enforces this must not itself contain the literals it
# forbids"). No path filter is applied to the scan below: if a future copy of
# this file spells a forbidden name, the guard reports it like any other hit.
private_name() {
  local head="$1" tail="$2"
  printf '%s-%s' "${head}" "${tail}"
}

private_names=(
  "$(private_name network codex-agent)"
  "$(private_name network site-esp)"
)
private_name_primary="${private_names[0]}"

self_path="$(readlink -f "${BASH_SOURCE[0]}")"

fail() {
  echo "FAIL no-private-mirror-reference: $*" >&2
  exit 1
}

# Public checkouts: this repository plus every sibling that is not the private
# mirror itself.
mapfile -t repositories < <(
  printf '%s\n' "${repo_root}"
  for candidate in "${workspace_root}"/network-*/; do
    candidate="${candidate%/}"
    [[ -d "${candidate}/.git" ]] || continue
    skip=0
    for private in "${private_names[@]}"; do
      [[ "$(basename "${candidate}")" == "${private}" ]] && skip=1
    done
    ((skip == 1)) && continue
    printf '%s\n' "${candidate}"
  done | LC_ALL=C sort -u
)

violations=0
for repository in "${repositories[@]}"; do
  # SCAN WHAT IS PUBLISHED, NOT WHAT HAPPENS TO BE ON DISK.
  #
  # This used to walk the working tree with `rg --hidden`, so a developer's scratch
  # (`/result`, `.test-scratch`, a venv, a hand-written note) could be reported as a
  # violation that CI never sees, and the same commit could pass locally and fail in CI.
  # The published tree is the tracked one: `git ls-files`. A directory that is not a git
  # checkout (rare, e.g. an exported tarball) falls back to the old walk.
  #
  # `*.lock` is no longer excluded: a `flake.lock` that pins a private repository would
  # carry its name in the URL, which is exactly the leak this guard exists for.
  #
  # THE SEARCH RUNS IN THE REPOSITORY IT IS JUDGING. `git ls-files` emits
  # repository-relative paths, so a `cd` around only the file list would make
  # ripgrep resolve those paths against the caller's directory. That is exactly
  # how run 46199602798 passed locally and failed in CI: the pinned sibling's
  # `scripts/controlled-document-language.sh` carried the private name, but the
  # scan searched this repository's `scripts/` and reported no hit. Keep the
  # listing and the search in the same subshell.
  scan_repository() {
    local repository="$1" private="$2"
    if git -C "${repository}" rev-parse --git-dir >/dev/null 2>&1; then
      (
        cd "${repository}" || exit 1
        git ls-files -z \
          | xargs -0 -r "${RG:-rg}" -n --no-messages --fixed-strings -- "${private}" --
      )
    else
      "${RG:-rg}" -n --hidden --no-messages --glob '!**/.git/**' \
        --fixed-strings -- "${private}" "${repository}" || true
    fi
  }

  mapfile -t hits < <(
    for private in "${private_names[@]}"; do
      scan_repository "${repository}" "${private}" \
        | sed "s|^|${repository}/|" \
        || true
    done
  )
  if ((${#hits[@]} > 0)); then
    for hit in "${hits[@]}"; do
      location="${hit%%:*}"
      echo "PRIVATE_REFERENCE: ${location#"${workspace_root}/"} (line $(echo "${hit}" | cut -d: -f2))" >&2
    done
    violations=$((violations + ${#hits[@]}))
  fi

  # A public tree must not carry a GitHub token or a workflow secret that
  # fetches a private repository.
  mapfile -t token_hits < <(
    rg -n --hidden --no-messages --glob '!**/.git/**' \
      'ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|ghs_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}' \
      "${repository}" || true
  )
  if ((${#token_hits[@]} > 0)); then
    for hit in "${token_hits[@]}"; do
      location="${hit%%:*}"
      echo "TOKEN_LITERAL: ${location#"${workspace_root}/"} (line $(echo "${hit}" | cut -d: -f2))" >&2
    done
    violations=$((violations + ${#token_hits[@]}))
  fi
done

((violations == 0)) || fail "${violations} private-name or token reference(s) in public trees"

echo "PASS no-private-mirror-reference: no private repository name or token in ${#repositories[@]} public tree(s)"
