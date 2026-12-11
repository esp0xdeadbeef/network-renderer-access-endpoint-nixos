#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# The CI test step installs a generated `nix` wrapper that adds --offline and,
# for every flake-evaluating command, --no-write-lock-file. That wrapper is the
# harness change that makes a path input override read-only while the store is
# closed. It lives inside the workflow YAML, so nothing else exercises it until a
# real CI test runs.
#
# This test extracts the wrapper from the owning workflow and drives it with a
# recording fake `nix`. It is offline and needs no store: the assertion is on the
# argv the wrapper would execute. A path input override must carry
# --no-write-lock-file, including when a global option precedes the subcommand.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="${repo_root}/.github/workflows/tests-matrix.yml"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

wrapper="${tmp_dir}/nix"
python3 - "${workflow}" "${wrapper}" <<'PY'
import pathlib
import re
import sys
import textwrap

workflow, out = map(pathlib.Path, sys.argv[1:3])
text = workflow.read_text()
match = re.search(
    r'(?ms)^\s*cat > "\$\{wrapper_dir\}/nix" <<WRAPPER\n(.*?)^\s*WRAPPER\s*$',
    text,
)
if not match:
    raise SystemExit(
        "cannot find the generated offline nix wrapper in .github/workflows/tests-matrix.yml"
    )

raw = match.group(1)
# THE HEREDOC IS UNQUOTED. A literal backtick or command substitution in the
# wrapper body is evaluated by the step that writes the file, not by the test
# that runs it. That produced `flake: command not found` and executed the text of
# a comment as a command in run 48847461688. The body must escape both forms.
if re.search(r'(?<!\\)`', raw):
    raise SystemExit(
        "the wrapper heredoc has an unescaped backtick; the generation step would "
        "execute the comment text instead of writing it to the wrapper"
    )
if re.search(r'(?<!\\)\$\(', raw):
    raise SystemExit(
        "the wrapper heredoc has an unescaped command substitution; the generation "
        "step would execute it instead of writing it to the wrapper"
    )
if re.search(r'(?<!\\)\$[0-9]', raw):
    raise SystemExit(
        "the wrapper heredoc has an unescaped positional parameter; the generation "
        "step would expand it instead of writing the comment to the wrapper"
    )

# THE TEST STEP USES NIX_NETNS, NOT THE STEP-LOCAL $GITHUB_ENV FILE. That prefix
# was built before this wrapper existed, so it must be rewritten here with the
# wrapper first in its baked PATH. Reading $GITHUB_ENV in this step would find a
# fresh, empty file and silently skip the assertion.
if re.search(r'NIX_NETNS[^\n]*sed[^\n]*GITHUB_ENV', text):
    raise SystemExit(
        "the wrapper step reads NIX_NETNS from the step-local GITHUB_ENV file; "
        "the assertion would be skipped"
    )
if 'netns="${NIX_NETNS:-}"' not in text:
    raise SystemExit("the wrapper step does not read the exported NIX_NETNS prefix")
if 'netns="${netns/env PATH=/env PATH=${wrapper_dir}:}"' not in text:
    raise SystemExit(
        "the wrapper step does not put the wrapper first in the namespace PATH"
    )
if not re.search(r"printf 'NIX_NETNS=%s\\n' \"\$\{netns\}\" >> \"\$GITHUB_ENV\"", text):
    raise SystemExit(
        "the wrapper step does not publish the rewritten NIX_NETNS for the test step"
    )

# The wrapper is written by an unquoted heredoc: `\$` and `\"` are escapes that
# the step shell removes, while ${real_nix} is the one value it expands. Escaped
# backticks in comments are literal there too. Keep the same conversion here,
# then make the real nix path injectable for the fake.
body = textwrap.dedent(raw)
body = body.replace(r'\$', '$').replace(r'\"', '"').replace(r'\`', '`')
body = re.sub(
    r'^real_nix="\$\{real_nix\}"$',
    'real_nix="${FAKE_REAL_NIX:?}"',
    body,
    flags=re.M,
)
out.write_text(body)
out.chmod(0o755)
PY

fake_bin="${tmp_dir}/bin"
mkdir -p "${fake_bin}"
cat >"${fake_bin}/real-nix" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_NIX_ARGS:?}"
FAKE
chmod +x "${fake_bin}/real-nix"

args_file="${tmp_dir}/args.txt"
run_wrapper() {
  : >"${args_file}"
  PATH="${tmp_dir}:${PATH}" \
    FAKE_REAL_NIX="${fake_bin}/real-nix" \
    FAKE_NIX_ARGS="${args_file}" \
    bash "${wrapper}" "$@"
}

assert_flag() {
  local label="$1" flag="$2"
  if ! grep -Fx -- "${flag}" "${args_file}" >/dev/null; then
    echo "FAIL ${label}: wrapper did not pass ${flag}" >&2
    sed 's/^/  /' "${args_file}" >&2
    exit 1
  fi
}

assert_no_flag() {
  local label="$1" flag="$2"
  if grep -Fx -- "${flag}" "${args_file}" >/dev/null; then
    echo "FAIL ${label}: wrapper passed unsupported ${flag}" >&2
    sed 's/^/  /' "${args_file}" >&2
    exit 1
  fi
}

main="${tmp_dir}/root"
child="${tmp_dir}/child"
mkdir -p "${main}" "${child}"
touch "${main}/flake.nix" "${child}/flake.nix"

run_wrapper run "path:${main}" --override-input child "path:${child}"
assert_flag "path override on nix run" --offline
assert_flag "path override on nix run" --no-write-lock-file

run_wrapper \
  --option experimental-features "nix-command flakes" \
  flake archive --json "path:${main}" \
  --override-input=child "path:${child}"
assert_flag "path override on flake archive behind a global option" --offline
assert_flag "path override on flake archive behind a global option" --no-write-lock-file

# `flake update` and `flake lock` are the commands that WOULD rewrite the
# tracked lock. Nix rejects --no-write-lock-file for these subcommands, so the
# wrapper must redirect the write to a scratch --output-lock-file instead. A
# regression that put the read-only flag here would turn the command into a
# usage failure rather than protecting the lock.
run_wrapper flake update
assert_flag "nix flake update" --offline
assert_flag "nix flake update" --output-lock-file
assert_no_flag "nix flake update" --no-write-lock-file

run_wrapper \
  --option experimental-features "nix-command flakes" \
  flake lock
assert_flag "nix flake lock behind a global option" --offline
assert_flag "nix flake lock behind a global option" --output-lock-file
assert_no_flag "nix flake lock behind a global option" --no-write-lock-file

# A caller-supplied output path must not be able to point these subcommands at
# the tracked lock. The wrapper replaces it with its scratch path.
caller_lock="${tmp_dir}/caller/flake.lock"
mkdir -p "$(dirname "${caller_lock}")"
run_wrapper flake update --output-lock-file "${caller_lock}"
if grep -Fx -- "${caller_lock}" "${args_file}" >/dev/null; then
  echo "FAIL nix flake update caller output lock: wrapper kept the tracked output path" >&2
  sed 's/^/  /' "${args_file}" >&2
  exit 1
fi
count="$(grep -cFx -- --output-lock-file "${args_file}" || true)"
if [[ "${count}" != 1 ]]; then
  echo "FAIL nix flake update caller output lock: expected one scratch --output-lock-file (${count} copies)" >&2
  sed 's/^/  /' "${args_file}" >&2
  exit 1
fi

# A caller that already supplied the flag must not get a second copy: Nix
# rejects duplicate options, and a duplicate would turn a read-only test into a
# usage failure rather than evidence.
run_wrapper --offline eval --no-write-lock-file --impure --expr 1
count="$(grep -cFx -- --no-write-lock-file "${args_file}" || true)"
if [[ "${count}" != 1 ]]; then
  echo "FAIL caller-supplied --no-write-lock-file was duplicated (${count} copies)" >&2
  sed 's/^/  /' "${args_file}" >&2
  exit 1
fi

echo "PASS offline nix wrapper keeps path input overrides lock-file read-only"
