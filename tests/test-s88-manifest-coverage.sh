#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-S88-MANIFEST-COVERAGE-001
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# THE MANIFEST MUST NAME EVERY S88 TEST, NOT ONLY THE ONES WITH THE OLD NAME.
#
# Run 46229685287 failed S88 integrity with
#
#   protected file is missing (a deleted test is a weakened test)
#   content changed: pinned a5c7a4b..., found 8a619c0...
#
# because `tests/test-s88-import-graph-coherence.sh` had been renamed to the
# trace-chain entrypoints that now carry its subject, while the manifest still
# named the old path. `tests/test-s88-test-integrity.sh` reported that correctly,
# but its "present but not pinned" scan only knows the `tests/test-s88-*.sh`
# spelling. Renamed S88 tests therefore fall outside that scan: the manifest can
# omit them, and an edit to one of them is invisible.
#
# This test is the missing coverage check. It discovers the entrypoints with the
# shared contract, identifies the ones whose subject is S88 (by name or by the
# subject line the test carries), and requires every one of them to be pinned by
# `tests/lib/s88-integrity.manifest`. It reads the checkout only: no nix process,
# no store, no network.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest="${repo_root}/tests/lib/s88-integrity.manifest"
discovery="${repo_root}/scripts/lib/discover-tests.sh"

[[ -f "${manifest}" ]] || {
  echo "FAIL s88-manifest-coverage: missing ${manifest}" >&2
  exit 1
}
[[ -f "${discovery}" ]] || {
  echo "FAIL s88-manifest-coverage: missing ${discovery}" >&2
  exit 1
}

python3 - "${repo_root}" "${manifest}" "${discovery}" <<'PY'
import pathlib
import re
import subprocess
import sys
import tempfile

root = pathlib.Path(sys.argv[1]).resolve()
manifest = pathlib.Path(sys.argv[2]).resolve()
discovery = pathlib.Path(sys.argv[3]).resolve()

# The subject is a property of the test, not of its current filename. Both
# spellings have to be covered: the canonical guard names the subject in its
# header, and the import-graph cases name it in their first paragraph.
subject_re = re.compile(r"S88 TEST INTEGRITY|S88 IMPORT-GRAPH COHERENCE", re.IGNORECASE)


def discovered_names(tree):
    out = subprocess.check_output(
        ["bash", "-c", 'source "$1"; discover_tests "$2"', "bash", str(discovery), str(tree)],
        cwd=tree,
        text=True,
    )
    return [line.strip() for line in out.splitlines() if line.strip()]


def is_s88_subject(path):
    if "s88" in path.name.lower():
        return True
    try:
        text = path.read_text(errors="surrogateescape")
    except OSError:
        return False
    return bool(subject_re.search(text))


def pinned_paths():
    paths = set()
    for line in manifest.read_text().splitlines():
        if not line or line.lstrip().startswith("#"):
            continue
        fields = line.split(None, 1)
        if len(fields) == 2 and re.fullmatch(r"[0-9a-f]{64}", fields[0]):
            paths.add(fields[1].strip())
    return paths


def unpinned(tree, pinned):
    tests = tree / "tests"
    missing = []
    for name in discovered_names(tree):
        path = tests / name
        if not (path.is_file() or path.is_symlink()):
            continue
        if not is_s88_subject(path):
            continue
        rel = f"tests/{name}"
        if rel not in pinned:
            missing.append(rel)
    return sorted(missing)


def fail(lines):
    print("FAIL s88-manifest-coverage: an S88 test is outside the pinned manifest:", file=sys.stderr)
    for line in lines:
        print(f"  {line}", file=sys.stderr)
    print(
        "  add its sha256 to tests/lib/s88-integrity.manifest in the same commit, "
        "so an edit to it cannot be silent",
        file=sys.stderr,
    )
    raise SystemExit(1)


pinned = pinned_paths()
missing = unpinned(root, pinned)
if missing:
    fail(missing)
print(f"PASS: every discovered S88 test is pinned ({len(pinned)} manifest entries)")

# The check is not vacuous. A seeded S88 entrypoint that is not pinned must be
# reported; pinning that entry must make the report go away. The seeds live in a
# temporary tests/ root, so the real checkout is never touched.
with tempfile.TemporaryDirectory() as tmp:
    tree = pathlib.Path(tmp)
    (tree / "tests").mkdir()
    seed = tree / "tests" / "test-s88-seeded.sh"
    seed.write_text(
        "#!/usr/bin/env bash\n"
        "# GAMP-ID: RTM-GUARD-CLAB-S88-SEEDED-001\n"
        "set -euo pipefail\n"
        "echo seeded\n",
        errors="surrogateescape",
    )
    seeded = unpinned(tree, set())
    if seeded != ["tests/test-s88-seeded.sh"]:
        print("FAIL s88-manifest-coverage: the seeded unpinned S88 test was not reported", file=sys.stderr)
        print(f"  found: {seeded}", file=sys.stderr)
        raise SystemExit(1)
    print("PASS SEEDED NEGATIVE: an unpinned S88 entrypoint is reported")

    if unpinned(tree, {"tests/test-s88-seeded.sh"}):
        print("FAIL s88-manifest-coverage: pinning the seed did not clear the report", file=sys.stderr)
        raise SystemExit(1)
    print("PASS SEEDED POSITIVE: a pinned S88 entrypoint is accepted")

print("PASS s88-manifest-coverage: every S88 entrypoint is protected by the manifest")
PY
