#!/usr/bin/env bash
# GAMP-ID: FS-172-HDS-020-SDS-010-SMS-010
# GAMP-SCOPE: software-module-test (consumed-path declaration and audit)
#
# FS-172 "Derived-Fact Source Necessity", FS-171 "Layer Ownership Invariants":
# a layer imports its input; it does not reconstruct it. The audit, its findings
# and its both-directions requirement are implemented once in
# `tests/lib/boundary-manifest.sh` (byte-identical in every network-* repository)
# and pointed at this repository's own `boundary/consumed-paths.nix`.
set -euo pipefail
repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
exec bash "${repo_root}/tests/lib/boundary-manifest.sh" "${repo_root}"
