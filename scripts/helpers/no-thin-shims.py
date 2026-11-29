#!/usr/bin/env python3
"""Detect entrypoints whose behaviour depends on a name, or that only delegate.

Two shapes are refused:

  shim        an entrypoint with no assertion construct and no case dispatch
              whose body is a single delegation to another script. Its evidence
              lives somewhere else, so reading the test tells you nothing.

  name-derived dispatcher
              an entrypoint that derives its case directory from its own
              basename and is named with a `-<slug>` qualifier, so the tests it
              runs change if it is renamed. Discovery matches names, so this is
              exactly the shape a rename can silently repoint.
"""
import re, sys, pathlib, subprocess

ASSERT = re.compile(r'\b(assert|fail\(|exit [1-9]|grep -q|\[\[ |-eq |-ne |raise |sys\.exit\(1\)|EXPECT|require)')
DISPATCH = re.compile(r'case_root=|discover_tests|mapfile -t cases')
BASENAME = re.compile(r'basename\s+"\$0"|basename\s+"\$\{BASH_SOURCE\[0\]\}"')
CHAIN = re.compile(r'^(FS-\d{3}-HDS-\d{3}-SDS-\d{3}-(?:SMS|SIT)-\d{3})')
DELEGATE = re.compile(r'^\s*"?\$\{?repo_root\}?/(scripts|tests|\.\.)/.*\.(sh|py)"?')
NOISE = re.compile(r'^\s*(#|set -[a-z]+$|$|repo_root=|helper_path=|tests_root=|workspace_root=|invoked_name=|trace_id=)')


def entrypoints(repo: pathlib.Path):
    d = repo / 'scripts' / 'lib' / 'discover-tests.sh'
    if d.exists():
        out = subprocess.run(['bash', '-c', f'source {d}; discover_tests {repo}'],
                             capture_output=True, text=True).stdout
        return [n for n in out.splitlines() if n.strip()]
    out = subprocess.run(['bash', '-c', f'''
        cd {repo}
        find tests -maxdepth 1 \\( -type f -o -type l \\) \\
          \\( -name 'test-*.sh' -o -name 'test_*.py' \\
             -o -regextype posix-extended -regex '.*/FS-[0-9]+-HDS-[0-9]+-SDS-[0-9]+-(SMS|SIT)-[0-9a-z][a-z0-9-]*(-[a-z0-9-]+)?\\.(sh|py)' \\) \\
          ! -name 'test.sh' -printf '%f\\n'
    '''], capture_output=True, text=True).stdout
    return [n for n in out.splitlines() if n.strip()]


def main(argv):
    ws = pathlib.Path(argv[1] if len(argv) > 1 else '.')
    shims, name_derived = [], []
    for repo in sorted(ws.glob('network-*')):
        for name in entrypoints(repo):
            p = repo / 'tests' / name
            try:
                text = p.read_text(errors='ignore')
            except OSError:
                continue
            body = [l for l in text.splitlines() if not NOISE.match(l)]
            has_assert = bool(ASSERT.search(text))
            has_dispatch = bool(DISPATCH.search(text))
            if not has_assert and not has_dispatch and any(DELEGATE.match(l) for l in body) \
               and len([l for l in body if not l.strip().startswith('#')]) <= 4:
                shims.append(f'{repo.name}/tests/{name}')
            if BASENAME.search(text) and has_dispatch:
                stem = re.sub(r'\.(sh|py)$', '', name)
                if not (repo / 'tests' / 'lib' / stem).is_dir():
                    m = CHAIN.match(stem)
                    if m and (repo / 'tests' / 'lib' / m.group(1)).is_dir():
                        name_derived.append(f'{repo.name}/tests/{name}')
    print('shims are not allowed: thin delegation entrypoints')
    for s in shims:
        print(f'  SHIM {s}')
    print('shims are not allowed: name-derived dispatchers whose case dir needs the suffix stripped')
    for s in name_derived:
        print(f'  NAME-DERIVED {s}')
    print(f'TOTAL shims={len(shims)} name-derived={len(name_derived)}')
    return 1 if shims or name_derived else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
