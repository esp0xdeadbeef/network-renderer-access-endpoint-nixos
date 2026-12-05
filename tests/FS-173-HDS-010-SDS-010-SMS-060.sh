#!/usr/bin/env bash
# GAMP-ID: FS-173-HDS-010-SDS-010-SMS-060
# GAMP-SCOPE: software-module-test
#
# SPEC:   GAMP/SMS/FS-173-HDS-010-SDS-010-SMS-060.md
# OWNER:  this network-renderer-* repository
# MODULE: the renderer row of the FS-173 layer boundary contract
#
# positive   a validated canonical bundle is accepted and its bundle identity is
#            preserved in the validated output
# negative 1 a raw control-plane artifact is rejected with
#            NR_RENDERER_BUNDLE_UNVALIDATED
# negative 2 a mutated bundle with the stamp kept is rejected with
#            NR_ARTIFACT_DIGEST_MISMATCH
# negative 3 an unvalidated platform binding is rejected with
#            NR_PLATFORM_BINDING_UNVALIDATED
# negative 4 a peer renderer's target artifact is rejected with
#            NR_RENDERER_BUNDLE_UNVALIDATED
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fail() {
  printf 'FAIL renderer-boundary: %s\n' "$*" >&2
  exit 1
}

system="$(nix eval --no-write-lock-file --impure --raw --expr 'builtins.currentSystem')"

eval_case() {
  RENDERER_REPO="${repo_root}" RENDERER_SYSTEM="${system}" RENDERER_MUTATION="${1:-}" \
    nix eval --no-write-lock-file --impure --json --expr '
      let
        f = builtins.getFlake ("path:" + builtins.getEnv "RENDERER_REPO");
        system = builtins.getEnv "RENDERER_SYSTEM";
        renderer = f.libBySystem.${system}.renderer;
        realization = f.inputs.network-realization-model;
        bundle = realization.lib.realize {
          input = import (builtins.toString realization + "/examples/cpm-result.nix");
          requestScope = { kind = "complete-artifact"; identity = "fs173-boundary"; };
          rootLockIdentity = "fs173-boundary-lock";
          producerRevision = realization.rev or "fs173-boundary";
        };
        mutation = builtins.getEnv "RENDERER_MUTATION";
        input =
          if mutation == "mutated-bundle" then
            {
              bundle = bundle // {
                canonical = builtins.removeAttrs bundle.canonical [ (builtins.head (builtins.attrNames bundle.canonical)) ];
              };
            }
          else if mutation == "unvalidated-binding" then
            { inherit bundle; platformBinding = { kind = "network-platform-binding"; bindingIdentity = "fake"; }; }
          else if mutation == "peer-renderer-output" then
            { bundle = { kind = "peer-renderer-target"; renderedHost = { }; renderedNetworks = { }; }; }
          else if mutation == "raw-cpm" then
            { bundle = { kind = "network-control-plane-artifact"; control_plane_envelope = { }; }; }
          else
            { inherit bundle; };
        validated = renderer.canonical.validateInput input;
      in
      {
        bundleIdentity = bundle.bundleIdentity;
        acceptedIdentity = validated.bundleIdentity;
        bindingIdentity = validated.bindingIdentity or null;
        identityMatches = validated.bundleIdentity == bundle.bundleIdentity;
        noBindingWhenNone = (validated.bindingIdentity or null) == null;
      }
    '
}

report="${tmp_dir}/report.json"
if ! eval_case >"${report}" 2>"${tmp_dir}/positive.err"; then
  fail "the validated canonical bundle was not accepted:
$(cat "${tmp_dir}/positive.err")"
fi
jq -e '.identityMatches and .noBindingWhenNone' "${report}" >/dev/null \
  || fail "input validation did not preserve the bundle identity"

run_negative() {
  local mutation="$1"
  local expected="$2"
  local out="${tmp_dir}/${mutation}.out"
  local err="${tmp_dir}/${mutation}.err"

  set +e
  eval_case "${mutation}" >"${out}" 2>"${err}"
  local rc=$?
  set -e

  ((rc != 0)) || fail "${mutation}: the foreign input was accepted instead of failing closed"
  grep -Fq "${expected}" "${err}" || fail "${mutation}: the rejection did not carry ${expected}
$(cat "${err}")"
  [[ ! -s "${out}" ]] || fail "${mutation}: the rejected input still produced an accepted identity"
}

run_negative raw-cpm NR_RENDERER_BUNDLE_UNVALIDATED
run_negative mutated-bundle NR_ARTIFACT_DIGEST_MISMATCH
run_negative unvalidated-binding NR_PLATFORM_BINDING_UNVALIDATED
run_negative peer-renderer-output NR_RENDERER_BUNDLE_UNVALIDATED

if ! eval_case >"${tmp_dir}/recovery.json" 2>"${tmp_dir}/recovery.err"; then
  fail "restoring the original bundle did not recover acceptance:
$(cat "${tmp_dir}/recovery.err")"
fi
jq -e '.identityMatches' "${tmp_dir}/recovery.json" >/dev/null \
  || fail "the recovery acceptance did not preserve the bundle identity"

echo "PASS renderer-boundary"
