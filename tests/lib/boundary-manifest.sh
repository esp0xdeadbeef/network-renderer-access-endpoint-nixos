#!/usr/bin/env bash
# GAMP-ID: FS-172-HDS-020-SDS-010-SMS-010
# GAMP-SCOPE: runner-only boundary audit; not SMT acceptance evidence.
#
# THE CONSUMED-PATH AUDIT, ONE IMPLEMENTATION FOR EVERY network-* REPOSITORY.
#
# FS-172-HDS-020-SDS-010-SMS-010: "every canonical JSON pointer a repository reads
# is declared, and every declared pointer is actually read". This file is the audit;
# each repository ships the same bytes and its own `boundary/consumed-paths.nix`
# (the declaration) and `boundary/entry.nix` (its public entries).
#
# Do NOT fork this file per repository. A divergent copy is how a class of reads
# stops being audited without anybody noticing -- the same reason
# `scripts/lib/discover-tests.sh` is byte-identical everywhere.
#
# Usage (from a case that supplies repo_root):
#     bash tests/lib/boundary-manifest.sh <repo-root>
#
# Findings (the SMS's own names):
#   BOUNDARY_DECL_MISSING      no boundary/consumed-paths.nix
#   BOUNDARY_DECL_EMPTY        the declaration declares nothing; author it from the
#                              FS rows, never from what the code happens to read
#   BOUNDARY_NOT_EXACT         an entry is a wildcard, prefix, bracket or section name
#   BOUNDARY_PATH_DEAD         a declared path no source reads
#   BOUNDARY_ENTRY_OPAQUE      a public entry has no introspectable argument set
#   BOUNDARY_ENTRY_ARGS        a public entry's argument set differs from its declaration
#   BOUNDARY_DERIVED_IDENTITY  identity parsed out of an input key
#   BOUNDARY_REGISTRY_UNVERSIONED  a derivation rule carries no version
#   BOUNDARY_RAW_MODEL_READ    a renderer-class repo reads the model directly
set -uo pipefail

repo_root="${1:?usage: boundary-manifest.sh <repo-root>}"
cd "${repo_root}" || exit 2
repo_name="$(basename "${repo_root}")"

fail=0
say_fail() { printf 'FAIL %s: %s\n' "$1" "$2" >&2; fail=1; }

has_nix() { command -v nix >/dev/null 2>&1; }

# ------------------------------------------------------------ declaration
decl="boundary/consumed-paths.nix"
if [[ ! -f "${decl}" ]]; then
  say_fail BOUNDARY_DECL_MISSING "${repo_name} ships no ${decl}: a layer that does not declare what it consumes cannot be audited (FS-172-HDS-020-SDS-010-SMS-010)"
else
  if has_nix; then
    read -r -a pointers < <(nix eval --json --no-write-lock-file --impure --expr \
      "map (e: e.pointer) (import ./${decl})" 2>/dev/null | tr -d '[]"' | tr ',' ' ')
    if (( ${#pointers[@]} == 0 )); then
      say_fail BOUNDARY_DECL_EMPTY "${repo_name} declares no consumed path. Author them from the FS rows this repository implements -- a declaration copied from what the code reads is a lie about the boundary"
    fi

    # C1: an entry must be an exact dotted path.
    for p in "${pointers[@]}"; do
      [[ -n "${p}" ]] || continue
      if [[ "${p}" == *'*'* || "${p}" == *'['* || "${p}" == *. ]]; then
        say_fail BOUNDARY_NOT_EXACT "${repo_name}: '${p}' is not an exact path (no wildcard, bracket, prefix or section name)"
        continue
      fi
      if [[ "$(tr -cd '.' <<<"${p}" | wc -c)" -lt 1 ]]; then
        say_fail BOUNDARY_NOT_EXACT "${repo_name}: '${p}' is a section name, not a pointer (FS-172-HDS-020-SDS-010-SMS-010)"
        continue
      fi
      leaf="${p##*.}"
      if ! grep -rqE "\.${leaf}\b|\b${leaf}\b" lib s88 src --include=*.nix 2>/dev/null; then
        say_fail BOUNDARY_PATH_DEAD "${repo_name}: declared path '${p}' is read by no source under lib/, s88/ or src/"
      fi
    done
  else
    say_fail BOUNDARY_DECL_UNREADABLE "${repo_name}: nix is not available to read ${decl}"
  fi
fi

# -------------------------------------------------------------- public entries
if [[ -f boundary/entry.nix ]] && has_nix; then
  while IFS=$'\t' read -r module declared_args; do
    [[ -n "${module}" ]] || continue
    [[ -f "${module}" ]] || { say_fail BOUNDARY_ENTRY_MISSING "${repo_name}: boundary/entry.nix names '${module}', which does not exist"; continue; }
    actual="$(nix eval --json --no-write-lock-file --impure --expr \
      "let f = import ./${module} { lib = (import (builtins.getFlake \"path:${repo_root}\").inputs.nixpkgs {}).lib; }; in builtins.attrNames (builtins.functionArgs f)" 2>/dev/null || echo '[]')"
    if [[ "${actual}" == "[]" && "${declared_args}" != "" ]]; then
      say_fail BOUNDARY_ENTRY_OPAQUE "${repo_name}: ${module} has no introspectable argument set (a bare pattern or \`...\`), so its consumed set cannot be declared; boundary/entry.nix declares [${declared_args}]"
    elif [[ "${declared_args}" != "" ]]; then
      expected="$(tr ',' '\n' <<<"${declared_args}" | sed '/^$/d' | sort | tr '\n' ' ')"
      got="$(tr -d '[]"' <<<"${actual}" | tr ',' '\n' | sed '/^$/d' | sort | tr '\n' ' ')"
      [[ "${expected}" == "${got}" ]] || say_fail BOUNDARY_ENTRY_ARGS "${repo_name}: ${module} takes [${got}]; boundary/entry.nix declares [${expected}]"
    fi
  done < <(nix eval --json --no-write-lock-file --impure --expr '
    let e = import ./boundary/entry.nix; in
    builtins.concatStringsSep "\n" (map (x: x.module + "\t" + builtins.concatStringsSep "," (x.args or [])) (e.entries or []))' 2>/dev/null | tr -d '"')
fi

# ------------------------------------------------------- identity from strings
derived_identity="$(grep -rnE 'builtins\.match "\^?\(\[\^\.\]\*\)' lib s88 src --include=*.nix 2>/dev/null || true)"
[[ -z "${derived_identity}" ]] || say_fail BOUNDARY_DERIVED_IDENTITY "${repo_name}: identity parsed out of an input key instead of read from a declared field (FS-171/FS-172):
${derived_identity}"

# ------------------------------------------------------- derivation registry
if [[ -f lib/field-classes.nix ]] && has_nix; then
  unversioned="$(nix eval --json --no-write-lock-file --impure --expr \
    "let lib = (import (builtins.getFlake \"path:${repo_root}\").inputs.nixpkgs {}).lib;
         fc = import ./lib/field-classes.nix { inherit lib; };
     in map (r: r.id or \"<no-id>\") (builtins.filter (r: !(r ? version)) (fc.derivedFields or []))" 2>/dev/null || echo '[]')"
  [[ "${unversioned}" == "[]" ]] || say_fail BOUNDARY_REGISTRY_UNVERSIONED "${repo_name}: derivation rules with no version (FS-172 requires a versioned registry): ${unversioned}"
fi

# --------------------------------------------------------- raw model reads
case "${repo_name}" in
  network-renderer-*)
    raw="$(grep -rnE 'cpm\.model|controlPlane\.model|semanticArtifact' s88 lib --include=*.nix 2>/dev/null | grep -v '/tests/' | head -20 || true)"
    [[ -z "${raw}" ]] || say_fail BOUNDARY_RAW_MODEL_READ "${repo_name}: a renderer reads the model directly instead of the validated bundle (FS-310-HDS-040-SDS-010-SMS-100/101):
${raw}"
    ;;
esac

if (( fail )); then
  echo "FAIL FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} consumed-path boundary is not declared and audited" >&2
  exit 1
fi
echo "PASS FS-172-HDS-020-SDS-010-SMS-010: ${repo_name} consumed paths declared and audited"
