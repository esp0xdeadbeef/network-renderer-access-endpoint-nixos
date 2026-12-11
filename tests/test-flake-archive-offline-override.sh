#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# `--override-input` is a path INPUT, not the flake being asked about. The
# offline archive helper must answer for the main ref even when the override
# comes after it, in either spelling. Otherwise a test that overrides an input
# gets an answer for the override checkout -- and a path override is exactly
# the evaluation that can refresh a lock file.
#
# No nix process is needed: the helper resolves lock inputs from sibling
# checkouts, so this stays a fast, offline structural test.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
helper="${repo_root}/tests/lib/bin/flake-archive-offline"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

main="${tmp_dir}/network-compiler"
override="${tmp_dir}/network-override"
sibling="${tmp_dir}/network-sibling"
mkdir -p "${main}" "${override}" "${sibling}"
touch "${main}/flake.nix" "${override}/flake.nix" "${sibling}/flake.nix"
cat >"${main}/flake.lock" <<'JSON'
{"nodes":{"root":{"inputs":{"network-sibling":"network-sibling"}},"network-sibling":{"locked":{"type":"path","path":"./network-sibling"}}},"root":"root","version":7}
JSON

check() {
  local label="$1"
  shift
  local out
  out="$("${helper}" --json "path:${main}" "$@")"
  if ! jq -e --arg root "${main}" --arg sibling "${sibling}" \
      '.path == $root and .inputs["network-sibling"].path == $sibling' \
      <<<"${out}" >/dev/null; then
    echo "FAIL ${label}: helper answered for the wrong flake" >&2
    printf '%s\n' "${out}" >&2
    exit 1
  fi
}

check "override after the main ref, --override-input=name" \
  --override-input=network-override "path:${override}"
check "override after the main ref, --override-input name" \
  --override-input network-override "path:${override}"

# THE FALLBACK IS STILL A NIX EVALUATION.
#
# When the main ref is not a checkout the helper cannot answer from siblings and
# delegates to `nix flake archive`. That path must carry the read-only flag: a
# caller's `--override-input ... path:` is exactly the evaluation Nix can use to
# refresh flake.lock from a warm cache while the network is closed. A fake nix
# records the argv, so this asserts the flag without needing a store or network.
fake_bin="${tmp_dir}/bin"
mkdir -p "${fake_bin}"
cat >"${fake_bin}/nix" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_NIX_ARGS:?}"
printf '%s\n' '{"inputs":{},"path":"fake"}'
SH
chmod +x "${fake_bin}/nix"
args_file="${tmp_dir}/fallback-args.txt"
check_fallback() {
  local label="$1"
  shift
  : >"${args_file}"
  if ! PATH="${fake_bin}:${PATH}" FAKE_NIX_ARGS="${args_file}" \
       "${helper}" --json "path:${tmp_dir}/not-a-checkout" "$@" >/dev/null; then
    echo "FAIL fallback ${label}: helper did not delegate to nix" >&2
    exit 1
  fi
  if ! grep -Fx -- --no-write-lock-file "${args_file}" >/dev/null; then
    echo "FAIL fallback ${label}: nix flake archive did not receive --no-write-lock-file" >&2
    sed 's/^/  /' "${args_file}" >&2
    exit 1
  fi
  if [[ "$(sed -n '1p' "${args_file}")" != flake || "$(sed -n '2p' "${args_file}")" != archive ]]; then
    echo "FAIL fallback ${label}: helper did not delegate to 'nix flake archive'" >&2
    sed 's/^/  /' "${args_file}" >&2
    exit 1
  fi
}

# Both spellings must stay read-only on the fallback. The parsing above skips an
# override's URL; if either spelling regressed, the helper would either answer for
# the override checkout or delegate without the lock flag.
check_fallback "--override-input=name" \
  --override-input=network-override "path:${override}"
check_fallback "--override-input name" \
  --override-input network-override "path:${override}"

echo "PASS flake-archive-offline keeps the main ref for path overrides and stays lock-file read-only"
