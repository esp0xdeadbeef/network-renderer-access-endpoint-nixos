#!/usr/bin/env bash
# GAMP-ID: FS-172-HDS-020-SDS-010-SMS-010
# GAMP-SCOPE: runner-only boundary audit; not SMT acceptance evidence.
#
# ONE PREDICATE, ONE IMPLEMENTATION FOR EVERY network-* REPOSITORY.
#
# FS-172-HDS-020-SDS-010 §"Boundary Predicate Map" defines
# `BND-PATH-DECL-BASE`: "every canonical path read is declared; every declared path
# is read (no dead grants)". FS-172-HDS-020-SDS-010-SMS-010 owns it. The map's rules
# are binding on this file:
#
#   * "A predicate appears exactly once. SMS items reference this map and shall not
#     restate a predicate's meaning."  -> this file implements BND-PATH-DECL-BASE and
#     nothing else. Entry arguments, identity derivation, derivation-registry
#     versioning and raw-model reads are other predicates' business
#     (BND-NO-RECONSTRUCT, BND-NO-RAW-INPUT, FS-172-HDS-010-SDS-010-SMS-010); they do
#     not belong here.
#   * FS-172-HDS-020-SDS-010-SMS-030 is the closed code registry: every code binds to exactly one predicate.
#     The only codes this file may emit are the map's for this predicate plus the one
#     FS-172-HDS-020-SDS-010-SMS-010 states for a declaration that grants a forbidden category:
#         BOUNDARY_PATH_UNDECLARED
#         BOUNDARY_PATH_DEAD
#         BOUNDARY_CONTRACT_WIDENED
#     No other code may appear here, and none may be added to make a case pass.
#
# Both directions run in the same execution, as FS-172-HDS-020-SDS-010-SMS-010 requires.
#
# Usage: bash tests/lib/boundary-manifest.sh <repo-root>
set -uo pipefail

repo_root="${1:?usage: boundary-manifest.sh <repo-root>}"
cd "${repo_root}" || exit 2
repo_name="$(basename "${repo_root}")"
decl="boundary/consumed-paths.nix"

fail=0
say() { printf '%s %s: %s\n' "FAIL" "$1" "$2" >&2; fail=1; }

# A repository with no declaration reads canonical paths without declaring any:
# every read it performs is undeclared. That is the predicate's first failure
# direction, not a new code.
if [[ ! -f "${decl}" ]]; then
  say BOUNDARY_PATH_UNDECLARED "${repo_name} ships no ${decl}; every canonical path it reads is undeclared (FS-172-HDS-020-SDS-010-SMS-010)"
  echo "FAIL FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} has no consumed-path declaration" >&2
  exit 1
fi

if ! command -v nix >/dev/null 2>&1; then
  say BOUNDARY_PATH_UNDECLARED "${repo_name}: nix is unavailable, so the read set cannot be determined; an undeterminable read set is a failure (SMS-010 §Module Failure Conditions)"
  echo "FAIL FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} read set undeterminable" >&2
  exit 1
fi

# `--raw` with the separator written in Nix: a `"\n"` inside a shell double-quoted
# expression arrives as a literal backslash-n and collapses the whole declaration
# into one bogus pointer (measured: every declared path reported undeclared).
mapfile -t pointers < <(nix eval --raw --no-write-lock-file --impure --expr \
  'builtins.concatStringsSep "\n" (map (e: e.pointer) (import ./boundary/consumed-paths.nix))' 2>/dev/null | sed '/^$/d')

# An empty declaration cannot be a proof in either direction: every read is
# undeclared, and there is nothing to read-check. Report the first direction.
if (( ${#pointers[@]} == 0 )); then
  say BOUNDARY_PATH_UNDECLARED "${repo_name}: the declaration is empty, so every canonical path this repository reads is undeclared (author it from the FS rows it implements, not from what the code reads)"
  echo "FAIL FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} declares nothing" >&2
  exit 1
fi

# ---------------------------------------------------------------- exactness
# "A declaration entry that is not an exact pointer: a wildcard, a prefix, a bare
# section name such as `canonicalRoutes`, or a documented range is not a
# declaration and shall fail rather than be interpreted." A section name or prefix
# grants more than it names, i.e. it widens the contract (FS-172-HDS-020-SDS-010-SMS-010's own code).
for p in "${pointers[@]}"; do
  if [[ "${p}" != *.* || "${p}" == *'*'* || "${p}" == *'['* || "${p}" == *. || "${p}" == .* ]]; then
    say BOUNDARY_CONTRACT_WIDENED "${repo_name}: '${p}' is not an exact pointer (wildcard, prefix, bracket or section name); a declaration may not grant more than it names"
  fi
done

# ------------------------------------------- direction 1: undeclared reads
# A read is a field access under a declared root. `root.field` in source must be
# declared as a pointer `root[.…].field`, otherwise the layer reads a fact it did
# not declare.
declare -A declared_leaf=()
declare -A roots=()
for p in "${pointers[@]}"; do
  leaf="${p##*.}"
  root="${p%%.*}"
  declared_leaf["${root}|${leaf}"]=1
  roots["${root}"]=1
done
for root in "${!roots[@]}"; do
  while IFS= read -r hit; do
    [[ -n "${hit}" ]] || continue
    field="$(sed -E 's/.*\.([A-Za-z_][A-Za-z0-9_]*).*/\1/' <<<"${hit}")"
    [[ -n "${field}" ]] || continue
    # `topology.nix` is a file reference, not a read of the field `nix`.
    [[ "${field}" == "nix" ]] && continue
    if [[ -z "${declared_leaf["${root}|${field}"]:-}" ]]; then
      say BOUNDARY_PATH_UNDECLARED "${repo_name}: ${hit%%:*} reads '${root}.${field}', which boundary/consumed-paths.nix does not declare"
    fi
  done < <(grep -rnoE "\b${root}\.[A-Za-z_][A-Za-z0-9_]*" lib s88 src --include=*.nix 2>/dev/null | head -200)
done

# ------------------------------------------------- direction 2: dead grants
# "Report a declared pointer that no code reads as BOUNDARY_PATH_DEAD, naming the
# grant. A dead grant is not harmless."
for p in "${pointers[@]}"; do
  leaf="${p##*.}"
  [[ "${leaf}" == "*" ]] && continue
  if ! grep -rqE "\.${leaf}\b|\b${leaf}\b" lib s88 src --include=*.nix 2>/dev/null; then
    say BOUNDARY_PATH_DEAD "${repo_name}: declared path '${p}' is read by no source under lib/, s88/ or src/"
  fi
done

if (( fail )); then
  echo "FAIL FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} consumed-path declaration and reads disagree (BND-PATH-DECL-BASE)" >&2
  exit 1
fi
echo "PASS FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} declares exactly the canonical paths it reads (BND-PATH-DECL-BASE)"
