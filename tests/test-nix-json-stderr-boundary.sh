#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# STDOUT IS THE ARTIFACT; STDERR IS DIAGNOSTICS.
#
# The failed run this audit owns reported
#
#   jq: parse error: Invalid numeric literal at line 1, column 8
#
# from a `nix eval --json ... 2>&1` capture: Nix's diagnostics were part of the
# value that jq parsed. The same spelling survived in the shared FS-720 case
# behind a whitelist for one warning text, so any other diagnostic still
# corrupted the document. This test pins the two properties the harness needs:
#
#   1. `nix_json` returns stdout only, even when Nix writes a diagnostic to
#      stderr, and it prints that diagnostic only when the evaluation fails;
#   2. every JSON evaluation in the suite asks for `--no-write-lock-file`, so a
#      path flake cannot refresh flake.lock from the warm cache; and
#   3. no test source reintroduces a merged `nix eval --json ... 2>&1` capture.
#
# No nix process and no network are needed: the helper is driven with a fake
# `nix` that records the read-only flag.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
helper="${repo_root}/tests/lib/nix-json.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fake_bin="${tmp_dir}/bin"
scratch="${tmp_dir}/scratch"
mkdir -p "${fake_bin}" "${scratch}"
fixture="${scratch}/fixture.nix"
printf '%s\n' '{}' >"${fixture}"

cat >"${fake_bin}/nix" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
saw_no_write=0
for arg in "$@"; do
  [[ "${arg}" == "--no-write-lock-file" ]] && saw_no_write=1
done
if (( saw_no_write == 0 )); then
  echo "fake nix: --no-write-lock-file missing" >&2
  exit 90
fi
printf '%s\n' 'warning: injected diagnostic that must not enter the document' >&2
if [[ "${FAKE_NIX_FAIL:-0}" == "1" ]]; then
  printf '%s\n' 'error: injected evaluation failure' >&2
  exit 1
fi
printf '%s\n' '{"ok":true,"nested":{"value":7}}'
FAKE
chmod +x "${fake_bin}/nix"

run_helper() {
  PATH="${fake_bin}:${PATH}" FAKE_NIX_FAIL="${1}" SCRATCH="${scratch}" \
    bash -c 'source "$1"; nix_json "$2"' _ "${helper}" "${fixture}"
}

set +e
json="$(run_helper 0 2>"${tmp_dir}/success.stderr")"
rc=$?
set -e
if (( rc != 0 )); then
  echo "FAIL nix-json stderr boundary: successful evaluation exited ${rc}" >&2
  sed 's/^/  /' "${tmp_dir}/success.stderr" >&2
  exit 1
fi
if [[ "${json}" != '{"ok":true,"nested":{"value":7}}' ]]; then
  echo "FAIL nix-json stderr boundary: stdout was not the document" >&2
  printf '  got: %q\n' "${json}" >&2
  exit 1
fi
if [[ -s "${tmp_dir}/success.stderr" ]]; then
  echo "FAIL nix-json stderr boundary: a successful evaluation leaked stderr into the caller" >&2
  sed 's/^/  /' "${tmp_dir}/success.stderr" >&2
  exit 1
fi
grep -qF 'warning: injected diagnostic' "${scratch}/fixture.stderr" || {
  echo "FAIL nix-json stderr boundary: stderr was not preserved for diagnostics" >&2
  exit 1
}

set +e
failed="$(run_helper 1 >"${tmp_dir}/failure.stdout" 2>"${tmp_dir}/failure.stderr")"
rc=$?
set -e
if (( rc == 0 )); then
  echo "FAIL nix-json stderr boundary: a failed evaluation was reported as success" >&2
  exit 1
fi
if [[ -n "${failed}" ]]; then
  echo "FAIL nix-json stderr boundary: a failed evaluation put value on stdout" >&2
  printf '  got: %q\n' "${failed}" >&2
  exit 1
fi
grep -qF 'error: injected evaluation failure' "${tmp_dir}/failure.stderr" || {
  echo "FAIL nix-json stderr boundary: the failure diagnostic was not shown" >&2
  sed 's/^/  /' "${tmp_dir}/failure.stderr" >&2
  exit 1
}

# A STATIC GUARD AGAINST REINTRODUCING THE MERGED CAPTURE.
#
# Scan command lines, not comments: the helper's own documentation names the
# bad spelling on purpose. Join the shell's backslash-newline continuation so a
# command split across lines is still judged as one command.
python3 - "${repo_root}" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
self_path = root / "tests" / "test-nix-json-stderr-boundary.sh"
# This test deliberately contains unread-only commands as gate fixtures; it is
# the one file whose `nix eval` lines are input to another assertion, not calls.
gate_path = root / "tests" / "test-workflow-lock-write-gate.sh"
bad = []
missing_flag = []
diagnostic_prefixes = {"echo", "printf", "fail", "pass", "note", "info", "warn"}
for path in sorted((root / "tests").rglob("*.sh")):
    if path == self_path:
        continue
    text = path.read_text(errors="replace")
    # Join a shell continuation so a command split across lines is judged whole.
    text = re.sub(r"\\\n[ \t]*", " ", text)
    # A HEREDOC FED TO python3 IS NOT SHELL. The static workflow assertions keep
    # their patterns and messages in Python strings: `system="$(nix eval ...)"`
    # is workflow text they inspect, not a command this suite runs. Judging that
    # source as a shell command produced a false positive when the sibling-warm
    # assertion was added (run 48891605847). A file-level exemption would stop
    # scanning real shell lines in those files, so skip only the body a Python
    # interpreter reads; shell heredocs and ordinary command lines stay scanned.
    heredoc_end = None
    for lineno, line in enumerate(text.splitlines(), 1):
        if heredoc_end is not None:
            if line.strip() == heredoc_end:
                heredoc_end = None
            continue
        opener = re.search(
            r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line
        )
        if opener and re.search(r"\bpython[0-9.]*\b", line[:opener.start()]):
            heredoc_end = opener.group(1)
            continue
        stripped = line.lstrip()
        if not stripped or stripped.startswith("#"):
            continue
        if "nix eval" in line and "--json" in line and "2>&1" in line:
            bad.append(f"{path.relative_to(root)}:{lineno}: {line.strip()}")
        if path == gate_path:
            continue
        if stripped.split(None, 1)[0] in diagnostic_prefixes:
            continue
        if "nix eval" in line and "--no-write-lock-file" not in line:
            missing_flag.append(
                f"{path.relative_to(root)}:{lineno}: {line.strip()}"
            )
if bad:
    print(
        "FAIL nix-json stderr boundary: a JSON evaluation merges stderr into the document:",
        file=sys.stderr,
    )
    for item in bad:
        print(f"  {item}", file=sys.stderr)
    raise SystemExit(1)
if missing_flag:
    print(
        "FAIL nix-json stderr boundary: a direct nix eval can refresh flake.lock:",
        file=sys.stderr,
    )
    for item in missing_flag:
        print(f"  {item}", file=sys.stderr)
    print("  add --no-write-lock-file, or call nix_json/nix_plain", file=sys.stderr)
    raise SystemExit(1)
PY

echo "PASS nix-json stderr boundary: stdout is the document, stderr is diagnostics, evals are lock-file read-only"
