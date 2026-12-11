#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-DISCOVER-TESTS-NO-HELPER-COPIES-001
# GAMP-SCOPE: runner-only discovery guard; not SMT acceptance evidence
#
# A COPY OF A TOOL IS NOT A TEST.
#
# Run 46438216082 discovered four trace-id-named copies of the validator tools
# under `tests/` and ran each one with no arguments. Each printed its usage and
# exited 1, so ten shards reported a red job for a tool that had not been asked
# to validate anything:
#
#   FAIL FS-100-HDS-010-SDS-010-SMS-010-validate-topology-conformance.sh (exit 1)
#   usage: ./tests/validate-topology-conformance.sh <canonical-bundle.json> ...
#
# The owning repair removed those copies and declared the six VM-matrix probes
# live, so discovery no longer lists either. The discovery contract is
# intentionally name-based, which means a future `cp tests/validate-*.sh
# tests/FS-...-validate-*.sh` would put the tool straight back into the matrix.
#
# This guard is the missing regression test for that edit. It does not change
# discovery: it checks the property discovery must preserve. A top-level helper
# that is not itself an entrypoint is compared by content with every discovered
# entrypoint. A discovered file whose body is a copied helper is a tool, not a
# test.
#
# The comparison ignores `# GAMP-ID:` lines. The failed copies were not
# byte-identical to the tools: their only difference was the trace-bound GAMP-ID
# header, which is exactly what a person copying a tool under an FS name would
# edit. A content check that reads the header as evidence would miss the copy it
# exists to catch.
#
# Seeds are created in a temporary tests/ root, never in the working tree. The
# local runner executes entrypoints in parallel, and a seed in the real tree
# would be visible to the suite's other repository-wide scanners. It runs
# entirely on the checked-out files: no nix process, no store, no network.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
discovery="${repo_root}/scripts/lib/discover-tests.sh"
[[ -f "${discovery}" ]] || {
  echo "FAIL discover-tests-no-helper-copies: missing ${discovery}" >&2
  exit 1
}

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT
mkdir -p "${tmp_root}/tests"

seed_copy="FS-999-HDS-999-SDS-999-SMS-999-copied-validator.sh"
seed_unique="test-seeded-unique-discovery-probe.sh"

# Print the discovered entrypoints under <root> that duplicate a top-level
# non-entrypoint helper in that same tree.
duplicate_entrypoints() {
  local root="$1"
  python3 - "${discovery}" "${root}" <<'PY'
import hashlib
import pathlib
import subprocess
import sys

discovery, root = sys.argv[1], pathlib.Path(sys.argv[2]).resolve()
tests = root / "tests"
out = subprocess.check_output(
    ["bash", "-c", f'source "{discovery}"; discover_tests "$PWD"'],
    cwd=root,
    text=True,
)
discovered = {name for name in out.splitlines() if name.strip()}

top_level = [
    path
    for path in tests.iterdir()
    if path.name.endswith(".sh")
    and (path.is_file() or path.is_symlink())
]
helpers = [path for path in top_level if path.name not in discovered]

def digest(path):
    body = [
        line
        for line in path.read_text(errors="surrogateescape").splitlines()
        if not line.startswith("# GAMP-ID:")
    ]
    return hashlib.sha256("\n".join(body).encode()).hexdigest()

by_hash = {}
for path in helpers:
    by_hash.setdefault(digest(path), []).append(path.name)

for name in sorted(discovered):
    path = tests / name
    if not (path.is_file() or path.is_symlink()):
        continue
    originals = by_hash.get(digest(path), [])
    if originals:
        print(f"{name}\t{', '.join(sorted(originals))}")
PY
}

fail() {
  echo "FAIL discover-tests-no-helper-copies: $*" >&2
  exit 1
}

# Baseline: the tree as committed must already be clean. This is the assertion
# that was red at the failed revision, where four validator copies were listed.
mapfile -t baseline < <(duplicate_entrypoints "${repo_root}")
if (( ${#baseline[@]} > 0 )); then
  printf '  discovered copy of a non-entrypoint helper:\n' >&2
  printf '    %s\n' "${baseline[@]}" >&2
  fail "remove the copy, or declare it with the GAMP-SCOPE header that owns it"
fi
echo "PASS: no discovered entrypoint is a copy of a top-level tool"

# Seeded negative: a trace-id-named copy of a real validator, with its GAMP-ID
# rewritten exactly as the failed copies had it, must be detected.
cp "${repo_root}/tests/validate-rendered-artifacts.sh" "${tmp_root}/tests/validate-rendered-artifacts.sh"
cp "${repo_root}/tests/validate-rendered-artifacts.sh" "${tmp_root}/tests/${seed_copy}"
sed -i 's/^# GAMP-ID:.*/# GAMP-ID: RTM-GUARD-CLAB-FS-999-HDS-999-SDS-999-SMS-999-COPIED-VALIDATOR-001/' \
  "${tmp_root}/tests/${seed_copy}"
chmod +x "${tmp_root}/tests/${seed_copy}"
mapfile -t seeded < <(duplicate_entrypoints "${tmp_root}")
if ! printf '%s\n' "${seeded[@]}" | grep -Fqx "${seed_copy}"$'\t'"validate-rendered-artifacts.sh"; then
  printf '  seeded validator copy was not detected; found:\n' >&2
  printf '    %s\n' "${seeded[@]}" >&2
  fail "the duplicate check missed a copied validator"
fi
echo "PASS SEEDED NEGATIVE: a copied validator tool is reported"

# Seeded positive: a genuinely new entrypoint must be discovered and must NOT be
# reported as a copy. This proves the check is content-based, not name-based,
# and that it did not simply reject everything.
printf '#!/usr/bin/env bash\nset -euo pipefail\necho unique-discovery-probe\n' >"${tmp_root}/tests/${seed_unique}"
chmod +x "${tmp_root}/tests/${seed_unique}"
mapfile -t seeded_unique < <(duplicate_entrypoints "${tmp_root}")
if printf '%s\n' "${seeded_unique[@]}" | grep -Fqx "${seed_unique}"; then
  fail "the duplicate check rejected a legitimate new entrypoint"
fi
mapfile -t discovered_now < <(
  # shellcheck source=/dev/null
  source "${discovery}"
  discover_tests "${tmp_root}"
)
if ! printf '%s\n' "${discovered_now[@]}" | grep -Fqx "${seed_unique}"; then
  fail "a new tests/test-*.sh entrypoint was not discovered"
fi
echo "PASS SEEDED POSITIVE: a new entrypoint is discovered and is not a copy"

rm -f "${tmp_root}/tests/${seed_copy}" "${tmp_root}/tests/${seed_unique}"
mapfile -t recovered < <(duplicate_entrypoints "${tmp_root}")
if (( ${#recovered[@]} > 0 )); then
  printf '  duplicate(s) left after removing the seeds:\n' >&2
  printf '    %s\n' "${recovered[@]}" >&2
  fail "seeded files were not removed cleanly"
fi
echo "PASS RECOVERY: the tree is clean again after removal"

echo "PASS discover-tests-no-helper-copies: discovery lists tests, not copied tools"
