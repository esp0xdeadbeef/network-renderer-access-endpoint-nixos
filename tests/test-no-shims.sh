#!/usr/bin/env bash
# GAMP-ID: FS-981-HDS-010-SDS-010-SMS-070
# GAMP-SCOPE: construction-test
#
# shims are not allowed.
#
# An entrypoint that only delegates its assertions to another script hides what
# it proves, and an entrypoint that derives its case directory from its own
# basename can be silently repointed by a rename -- the two ways this repository
# has lost tests without a red job. This guard fails on either shape.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="${NETWORK_WORKSPACE_ROOT:-$(cd "${repo_root}/.." && pwd)}"
python3 "${repo_root}/scripts/helpers/no-thin-shims.py" "${workspace_root}"
