#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-ENDPOINT-FS-310-HDS-030-SDS-010-SMS-110-FAIL-CLOSED-VERDICTS-001
# GAMP-SCOPE: construction-test
#
# Fail-closed verdicts for the access-endpoint renderer.
#
# The renderer writes an nft forward guard that isolates endpoint bridges from
# the ISP VLAN. It used to create that chain with `policy accept` and then add
# only drop rules, so every forwarded packet that matched none of them was
# accepted: the guard isolated some subnets and forwarded everything else.
#
# What must hold now:
#   1. every filter chain the renderer hooks on forward or input is `policy drop`;
#   2. the traffic the guard does not isolate is allowed by an explicit rule, so
#      a missing or failed allow blocks traffic instead of forwarding it;
#   3. no verdict may be derived from absent input by defaulting to accept.
#
# nat chains are exempt: an nft nat chain must default to accept to be usable.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_root="${repo_root}/lib"

fail() {
  echo "FAIL access-endpoint-fail-closed-verdicts: $*" >&2
  exit 1
}

[[ -d "${source_root}" ]] || fail "expected renderer sources under ${source_root}"

# --- 1. forward/input hooks default to drop --------------------------------
accept_hooks="$(
  grep -rn --include='*.nix' -E 'type filter hook (forward|input).*policy accept' "${source_root}" || true
)"
if [[ -n "${accept_hooks}" ]]; then
  echo "${accept_hooks}" >&2
  fail "a filter chain hooked on forward/input defaults to accept"
fi

drop_hooks="$(
  { grep -rn --include='*.nix' -E 'type filter hook (forward|input).*policy drop' "${source_root}" || true; } \
    | wc -l
)"
[[ "${drop_hooks}" -ge 1 ]] \
  || fail "no forward/input filter chain is emitted with policy drop"

# --- 2. the non-isolated traffic is allowed by an explicit rule ------------
grep -qr --include='*.nix' -E 'nft add rule inet filter forward accept' "${source_root}" \
  || fail "the drop-policy forward guard has no explicit accept rule, so it now blocks traffic it used to forward"

# --- 3. no verdict default may allow --------------------------------------
fail_open_defaults="$(
  grep -rn --include='*.nix' -E '(\?|or|else)[[:space:]]+"(accept|allow)"' "${source_root}" || true
)"
if [[ -n "${fail_open_defaults}" ]]; then
  echo "${fail_open_defaults}" >&2
  fail "verdict defaults that allow are present"
fi

echo "PASS access-endpoint-fail-closed-verdicts: forward hooks drop by default, the guard's allow is explicit, no fail-open verdict defaults"
