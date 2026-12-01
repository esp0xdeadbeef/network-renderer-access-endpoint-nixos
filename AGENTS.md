# AGENTS.md: network-renderer-access-endpoint-nixos

Instructions for AI agents working in this repository.

## CI: check the last GitHub Actions run, then fix what it reports

GitHub Actions is the source of truth for whether this repository is healthy.
The workflows live in `.github/workflows/`.

`tests-matrix.yml` runs on every push to `main`, and on demand. It is the only
workflow: one job per test, discovered from the repository's own contract, with the
flake check as the job every test job waits behind -- a commit that does not evaluate
never starts 288 test jobs, and "CI is green" cannot mean "the flake evaluates" while
the tests are still running. A test that fails is the answer for that commit.

`flake-lock-update.yml`, where present, bumps `flake.lock` nightly and pushes
only when the flake still checks.

### Before you start, and before you call a task done

```bash
gh run list --limit 5                # newest runs first
gh run view <run-id>                 # per-job pass/fail
gh run view <run-id> --log-failed    # only the failing step's output
gh run watch <run-id>                # follow a run you just pushed
```

Do not report work as complete while the newest run on `main` is red. Quote the
run id and its conclusion in your summary.

### Reproducing a failure

Run exactly what the job runs, from the repository root:

```bash
nix flake check --no-build -L --show-trace
NETWORK_REPO_DIRECT_TEST_OK=1 ./run-all-tests.sh
```

`NETWORK_REPO_DIRECT_TEST_OK=1` is what CI sets; it silences the
"direct repo tests are partial" guard, so leaving it off changes behaviour.

### Fixing rules

1. Fix the root cause in the layer that owns the behaviour. A red job is a
   defect in this repository — never "pre-existing", "environmental", "a
   flake", or "not mine".
2. Never make a test pass by deleting it, weakening an assertion, adding a
   skip/opt-in flag, or widening an error path with `|| true`. A test that
   passes because it stopped asserting is still a failure.
3. If the documentation a test asserts is stale, update the documentation *and*
   the test to the current contract. Do not bend the code to an obsolete spec.
4. If a tool is missing from the runner, add it to the `Install test
   dependencies` step. Do not guard the test on the tool's absence.
5. Tests that need live infrastructure (containers, live hosts, secrets) stay
   opt-in and must remain skipped in CI; they must not become silently passing
   because the environment lacks them.


## Renderer Boundary — Fix It Upstream, The Renderer Only Gets Smaller

A renderer maps named realization facts from the validated canonical bundle. It
does not decide what those facts are, and it is **never** where a missing fact is
resolved.

- **If the fact you need is not a named canonical field, fix it upstream on
  `main` — not here.** Make the upstream fix (`network-control-plane-model` for
  the fact, `network-realization-schema` for the shape, `network-realization-model`
  for the projection) on the branch that lands on `main`, then map it. A clean
  `git status` with an unlanded upstream gap is `COMMIT_BLOCKED`, not success.
  The renderer, the upstream fix, and the SMT/SIT/HAT/SAT row are the same unit
  of work.
- **Never reconstruct a fact in the renderer.** No classifying from a hostname,
  path, fixture, or example name; no deriving a table, lane, route, role, nat,
  dns, or firewall rule from a relation record, a `backingRef`, or a name that
  happens to look right; no `substring`/`splitString`/regex/pattern-match on a
  canonical identity to slice the answer out; no `or "literal"` / `or true`
  default for a modeled fact; no reading a whole-node or whole-site `facts` blob
  to reach a field the contract did not name. If the mapping is not a direct read
  of a named field, the fact is missing upstream — fix it there.
- **A renderer must fail closed with a named diagnostic** when the canonical
  bundle does not let a fact be mapped. That failure is the signal to go fix the
  producer, not to add a fallback. Every renderer patch in this area that "made
  the HAT work" by choosing a value or slicing a name has had to be reverted
  (`FS-260-HDS-010-SDS-010`, `FS-310-HDS-040-SDS-010-SMS-100`,
  `FS-320-HDS-050-SDS-010-SMS-010`).
- **One object carrying many facts is a fact set, not a node label.** A node that
  is both an access space and a core, or a surface that is both internal and
  external, arrives as a set of role/surface facts. A renderer that can only see
  a scalar `role`/single label is looking at a schema defect — fix the schema
  upstream; do not branch on the node to fake co-location.
- **Never evade the check to look done.** No split strings, character lists,
  base64/escaped payloads, dynamic code generation, broad ignores, skipped
  assertions, weakened asserts, `|| true`, or allowlists that hide the gap. A
  test that passes because it stopped asserting, and a renderer that passes by
  reconstructing a fact, are both still red.
- **Only genuine, user-owned blocks stop.** URS/FS changes and a missing
  secret/credential are user decisions — raise them with the smallest proposed
  diff. Everything supplier-owned is yours to fix on `main` now.
