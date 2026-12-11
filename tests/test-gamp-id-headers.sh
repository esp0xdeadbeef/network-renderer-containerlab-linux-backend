#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-GAMP-ID-HEADERS-001
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# A LOCK BUMP MUST NOT DELETE A TEST'S IDENTITY.
#
# `e57dd59` gave every test-layer entrypoint an explicit identity: a case is
# named from its trace chain, and a guard/helper carries a `# GAMP-ID:` header.
# The header is the only thing that binds a test to the requirement it enforces,
# so deleting it turns a traceable guard into an anonymous script.
#
# Run 46301077194 failed on exactly that. Its commit b5d30d3 is titled
# `chore(flake): pick up the CPM route-carrier fix`, but the diff also removed
# the `# GAMP-ID:` line from 19 files under `tests/`. Three of them are pinned
# by `tests/lib/s88-integrity.manifest`, so `test-s88-test-integrity.sh` caught
# those three:
#
#   FAIL S88-INTEGRITY: 3 protected file(s) differ from the pinned manifest.
#   TAMPERED tests/FS-960-HDS-010-SDS-016-SMS-020-...: content changed
#
# The other sixteen had no guard at all. The S88 manifest protects only the four
# files it names, so a header deleted from a non-protected test is invisible.
# b26b506 restored all nineteen headers; this test is the missing protection for
# the next lock/codegen commit that strips one.
#
# The invariant enforced here is deliberately narrow and mechanical:
#   * every top-level `tests/*.sh` / `tests/*.py` file carries a GAMP-ID header,
#     except the two runners (`run-one.sh`, `test.sh`), which are named by role;
#   * a symlinked case is checked through its target, so the shared dispatcher
#     `tests/lib/run-sms-cases.sh` -- which b5d30d3 also stripped -- is covered
#     by the cases that link to it.
#
# It reads the checkout only: no nix process, no store, no network. The seeded
# negatives prove the check is not vacuous, and the seeded positive proves it
# did not simply reject everything.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Print every top-level test/tool whose first lines carry no `# GAMP-ID:`.
# Symlinks are resolved and de-duplicated so a shared target is judged once.
missing_headers() {
  local root="$1"
  python3 - "${root}" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1]).resolve()
tests = root / "tests"
runners = {"run-one.sh", "test.sh"}
missing = []
seen = set()

for path in sorted(tests.iterdir()):
    if path.name in runners:
        continue
    if not (path.is_file() or path.is_symlink()):
        continue
    if path.suffix not in (".sh", ".py"):
        continue
    target = path.resolve() if path.is_symlink() else path
    if target in seen:
        continue
    seen.add(target)
    try:
        lines = target.read_text(errors="surrogateescape").splitlines()
    except OSError:
        missing.append(f"{path.name} -> {target}")
        continue
    if not any(line.startswith("# GAMP-ID:") for line in lines[:10]):
        display = path.name
        if path.is_symlink():
            display = f"{path.name} -> {target.relative_to(root)}"
        missing.append(display)

for entry in missing:
    print(entry)
PY
}

fail() {
  echo "FAIL test-gamp-id-headers: $*" >&2
  exit 1
}

# Baseline: the tree as committed must already satisfy the invariant. This is
# the assertion that was red at b5d30d3, where b26b506 later restored the
# deleted headers.
mapfile -t baseline < <(missing_headers "${repo_root}")
if (( ${#baseline[@]} > 0 )); then
  echo "  test-layer file(s) with no # GAMP-ID: header:" >&2
  printf '    %s\n' "${baseline[@]}" >&2
  fail "restore the identity header that the lock/codegen change deleted"
fi
echo "PASS: every top-level test/tool and every symlinked case target carries a GAMP-ID"

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT
mkdir -p "${tmp_root}/tests"

# Seeded negative: a test with no header must be reported.
cat >"${tmp_root}/tests/test-seeded-no-identity.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo seeded
EOF
mapfile -t seeded < <(missing_headers "${tmp_root}")
if ! printf '%s\n' "${seeded[@]}" | grep -Fqx "test-seeded-no-identity.sh"; then
  printf '  seeded headerless test was not reported; found:\n' >&2
  printf '    %s\n' "${seeded[@]}" >&2
  fail "the check missed a test with no identity header"
fi
echo "PASS SEEDED NEGATIVE: a test with no GAMP-ID header is reported"

# Seeded positive: a test that carries its header must be accepted.
cat >"${tmp_root}/tests/test-seeded-with-identity.sh" <<'EOF'
#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-SEEDED-IDENTITY-001
set -euo pipefail
echo seeded
EOF
mapfile -t seeded < <(missing_headers "${tmp_root}")
if printf '%s\n' "${seeded[@]}" | grep -Fqx "test-seeded-with-identity.sh"; then
  fail "the check rejected a test that carries a GAMP-ID header"
fi
echo "PASS SEEDED POSITIVE: a test with a GAMP-ID header is accepted"

# Seeded negative: a symlinked case is judged by its target, which is how the
# shared `tests/lib/run-sms-cases.sh` dispatcher is covered.
cat >"${tmp_root}/tests/test-seeded-symlink.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo seeded
EOF
ln -s test-seeded-symlink.sh "${tmp_root}/tests/test-seeded-symlink-case.sh"
mapfile -t seeded < <(missing_headers "${tmp_root}")
if ! printf '%s\n' "${seeded[@]}" | grep -q 'test-seeded-symlink-case.sh'; then
  printf '  seeded headerless symlink target was not reported; found:\n' >&2
  printf '    %s\n' "${seeded[@]}" >&2
  fail "the check missed a symlinked case whose target has no header"
fi
echo "PASS SEEDED NEGATIVE: a symlinked case is checked through its target"

# Recovery: after removing the seeds the temporary tree is clean again.
rm -f "${tmp_root}/tests/test-seeded-no-identity.sh" \
      "${tmp_root}/tests/test-seeded-with-identity.sh" \
      "${tmp_root}/tests/test-seeded-symlink.sh" \
      "${tmp_root}/tests/test-seeded-symlink-case.sh"
mapfile -t recovered < <(missing_headers "${tmp_root}")
if (( ${#recovered[@]} > 0 )); then
  printf '  seed(s) left after removal:\n' >&2
  printf '    %s\n' "${recovered[@]}" >&2
  fail "seeded files were not removed cleanly"
fi
echo "PASS RECOVERY: the temporary tree is clean again"

echo "PASS test-gamp-id-headers: every test-layer entrypoint carries its GAMP-ID"
