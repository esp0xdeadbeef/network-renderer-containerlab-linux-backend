#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-LIVE-PROBE-SCOPE-001
# GAMP-SCOPE: runner-only discovery guard; not SMT acceptance evidence
#
# A LIVE PROBE IS NOT A CI TEST.
#
# Run 46291168817 discovered six FS-780-HDS-010-SDS-010-SMS-010 VM-matrix
# launchers under `tests/` and ran them on the runner. Each one starts QEMU
# workers or a tmux session and drives them over SSH, so each failed before it
# could test anything:
#
#   [vm-matrix] worker 0 failed; log: .../worker-0.log
#   FAIL FS-780-...-run-vm-example-matrix.sh (exit 1)
#   error connecting to /tmp/tmux-0/default (No such file or directory)
#   FAIL FS-780-...-start-vm-example-matrix-tmux.sh (exit 1)
#
# The owning repair declared those probes with `# GAMP-SCOPE: live`, which
# `scripts/lib/discover-tests.sh` already excludes by contract, and made the
# non-tmux launchers call the live VM case instead of the trace dispatcher. The
# copied-validator half of the same run is guarded by
# `test-discover-tests-no-helper-copies.sh`.
#
# Nothing guarded the live-scope declaration itself. Removing the header from
# one launcher puts it straight back into the matrix, and a new launcher copied
# from an old one has the same problem. This guard detects the property that
# matters: a discovered entrypoint that starts a VM or tmux session must have
# declared itself live instead.
#
# It reads the checkout only: no nix process, no store, no network. Seeds live
# in a temporary tests/ root so the parallel local runner never sees them.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
discovery="${repo_root}/scripts/lib/discover-tests.sh"
[[ -f "${discovery}" ]] || {
  echo "FAIL live-probe-scope: missing ${discovery}" >&2
  exit 1
}

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT
mkdir -p "${tmp_root}/tests"

seed_probe="FS-999-HDS-999-SDS-999-SMS-999-vm-probe.sh"

# Print every discovered entrypoint under <root> that contains a command only a
# live probe would run. The markers are command spellings, not trace names:
# renaming a launcher cannot hide it, and an ordinary test that merely mentions
# QEMU in prose is not matched.
discovered_live_probes() {
  local root="$1"
  python3 - "${discovery}" "${root}" <<'PY'
import pathlib
import re
import subprocess
import sys

discovery, root = sys.argv[1], pathlib.Path(sys.argv[2]).resolve()
tests = root / "tests"
out = subprocess.check_output(
    ["bash", "-c", 'source "$1"; discover_tests "$2"', "bash", discovery, str(root)],
    cwd=root,
    text=True,
)
discovered = {name for name in out.splitlines() if name.strip()}

# The launchers start a VM matrix, a QEMU process, or a tmux session. Any one
# of these commands means the file needs a running builder host, not a runner.
markers = (
    "CLAB_VM_MATRIX_WORKERS",
    "qemu-system",
    "tmux has-session",
    "tmux new-session",
    "tmux set-option",
)
live_re = re.compile(r"(?m)^#\s*GAMP-SCOPE:.*\blive\b")

for name in sorted(discovered):
    # This guard names the markers in its own source; it is a scanner, not a
    # probe, and would otherwise report itself and only itself.
    if name == "test-live-probe-scope.sh":
        continue
    path = tests / name
    if not (path.is_file() or path.is_symlink()):
        continue
    text = path.read_text(errors="surrogateescape")
    if not any(marker in text for marker in markers):
        continue
    if live_re.search(text):
        print(f"{name}\tdeclared live but still discovered")
    else:
        print(f"{name}\tstarts a live VM/tmux session without a live scope")
PY
}

fail() {
  echo "FAIL live-probe-scope: $*" >&2
  exit 1
}

# Baseline: the tree as committed must already exclude every live probe from
# discovery. This was red at the failed revision, where the six launchers were
# listed and executed with no arguments.
mapfile -t baseline < <(discovered_live_probes "${repo_root}")
if (( ${#baseline[@]} > 0 )); then
  printf '  discovered live probe(s):\n' >&2
  printf '    %s\n' "${baseline[@]}" >&2
  fail "declare the probe with '# GAMP-SCOPE: live' so discovery leaves it out"
fi
echo "PASS: no discovered entrypoint starts a live VM/tmux session"

# Seeded negative: a trace-id-named VM launcher with no live declaration must
# be discovered and reported. This is the failed file's shape.
cat >"${tmp_root}/tests/${seed_probe}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
workers="${CLAB_VM_MATRIX_WORKERS:-1}"
tmux has-session -t probe 2>/dev/null || true
EOF
mapfile -t seeded < <(discovered_live_probes "${tmp_root}")
if ! printf '%s\n' "${seeded[@]}" | grep -Fqx "${seed_probe}"$'\t'"starts a live VM/tmux session without a live scope"; then
  printf '  seeded live probe was not reported; found:\n' >&2
  printf '    %s\n' "${seeded[@]}" >&2
  fail "the check missed a live probe that discovery would run"
fi
echo "PASS SEEDED NEGATIVE: an undeclared VM launcher discovered as a test is reported"

# Seeded positive: the same launcher with its live declaration is excluded from
# discovery and is not reported. This proves the guard accepts the owning repair
# instead of rejecting every launcher by name.
{
  printf '#!/usr/bin/env bash\n'
  # Kept off column zero here: this guard is itself a discovered top-level
  # test, and a literal live header in its source would exclude the guard as
  # though it were the probe. The seed file below still gets the header at
  # column zero, which is what discovery reads.
  printf '%s\n' '# GAMP-SCOPE: live probe; starts QEMU VMs and a tmux session on a builder host'
  printf 'set -euo pipefail\n'
  printf 'workers="${CLAB_VM_MATRIX_WORKERS:-1}"\n'
  printf 'tmux has-session -t probe 2>/dev/null || true\n'
} >"${tmp_root}/tests/${seed_probe}"
mapfile -t seeded < <(discovered_live_probes "${tmp_root}")
if printf '%s\n' "${seeded[@]}" | grep -Fq "${seed_probe}"$'\t'; then
  printf '  declared live probe was still reported; found:\n' >&2
  printf '    %s\n' "${seeded[@]}" >&2
  fail "a live-scoped launcher must be excluded, not reported"
fi
if bash -c 'source "$1"; discover_tests "$2"' bash "${discovery}" "${tmp_root}" \
  | grep -Fqx "${seed_probe}"; then
  fail "a launcher declaring GAMP-SCOPE live was still discovered as a test"
fi
echo "PASS SEEDED POSITIVE: a live-scoped launcher is excluded from discovery"

# Recovery: removing the seed leaves the temporary tree clean again.
rm -f "${tmp_root}/tests/${seed_probe}"
mapfile -t recovered < <(discovered_live_probes "${tmp_root}")
if (( ${#recovered[@]} > 0 )); then
  printf '  live probe(s) left after removing the seed:\n' >&2
  printf '    %s\n' "${recovered[@]}" >&2
  fail "the seeded file was not removed cleanly"
fi
echo "PASS RECOVERY: the temporary tree is clean again after removal"

echo "PASS live-probe-scope: discovery lists tests, not live VM/tmux probes"
