#!/usr/bin/env bash
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# Every direct `nix eval` in the test layer must carry --no-write-lock-file.
#
# The CI workflow installs a wrapper that adds the flag to every flake-evaluating
# command, and the post-run step asserts the checkout's flake.lock was not
# rewritten. Both are necessary, but neither covers a focused local run: a test
# started with `bash tests/run-one.sh ...` uses the real nix, so a path flake or
# an override-input path can resolve inputs from the warm cache and refresh the
# tracked lock before the post-run assertion ever sees it.
#
# This is the test-layer half of the same invariant the workflow enforces. It is
# deliberately a structural scan: it needs no nix process and no network.
#
# The workflow-gate and wrapper fixtures deliberately contain unread-only
# commands as INPUTS to the gate assertions; executing them is the gate's job,
# not this scanner's. They are exempt by exact path.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"

python3 - <<'PY'
import pathlib
import re
import subprocess
import sys

root = pathlib.Path.cwd()

# Fixtures whose bare commands are test inputs, not executions. This file is
# included because the scan pattern itself contains the words it forbids.
exempt = {
    "tests/test-nix-eval-lock-readonly.sh",
    "tests/test-workflow-lock-write-gate.sh",
    "tests/test-offline-nix-wrapper-lock-readonly.sh",
    "tests/test-flake-archive-offline-override.sh",
    "tests/test-lock-readonly-assertion.sh",
}

tracked = subprocess.check_output(
    ["git", "ls-files", "tests", "scripts"], text=True, cwd=root
).splitlines()
paths = [
    root / p
    for p in tracked
    if p.endswith((".sh", ".py")) and p not in exempt
]

diagnostic_prefixes = {"echo", "printf", "fail", "pass", "note", "info", "warn"}
eval_re = re.compile(r"(?<![A-Za-z0-9_-])nix\s+eval\b")
py_nix_eval_re = re.compile(
    r"\[\s*[\"']nix[\"']\s*,\s*[\"']eval[\"']"
)
override_re = re.compile(r"(?<![A-Za-z0-9_-])--override-input(?:=|\s)")
output_lock_re = re.compile(
    r"--output-lock-file(?:=|\s+)(?:\"([^\"]+)\"|'([^']+)'|([^\s;]+))"
)

missing_evals = []
unsafe_overrides = []

for path in sorted(paths):
    text = path.read_text(errors="replace")
    # Join a shell continuation so a command split across physical lines is
    # judged whole, exactly as the shell will run it.
    text = re.sub(r"\\\n[ \t]*", " ", text)
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        first = stripped.split(None, 1)[0]
        if first in diagnostic_prefixes:
            continue

        has_eval = bool(eval_re.search(line) or py_nix_eval_re.search(line))
        if has_eval and "--no-write-lock-file" not in line and "--output-lock-file" not in line:
            missing_evals.append(f"{path.relative_to(root)}:{lineno}: {stripped}")

        # A path override is the other evaluation that can write the tracked
        # lock. The flag or a scratch output lock is required here too.
        if override_re.search(line) and "--no-write-lock-file" not in line:
            targets = [
                next(group for group in match.groups() if group)
                for match in output_lock_re.finditer(line)
            ]
            safe = bool(targets) and all(not (t == "flake.lock" or t.endswith("/flake.lock")) for t in targets)
            if not safe:
                unsafe_overrides.append(f"{path.relative_to(root)}:{lineno}: {stripped}")

if missing_evals:
    print(
        "FAIL nix eval lock-readonly: a direct nix eval can refresh flake.lock:",
        file=sys.stderr,
    )
    for item in missing_evals:
        print(f"  {item}", file=sys.stderr)
    print(
        "  add --no-write-lock-file, or call a helper that does",
        file=sys.stderr,
    )
    raise SystemExit(1)

if unsafe_overrides:
    print(
        "FAIL nix eval lock-readonly: a path input override can refresh flake.lock:",
        file=sys.stderr,
    )
    for item in unsafe_overrides:
        print(f"  {item}", file=sys.stderr)
    print(
        "  add --no-write-lock-file (or a scratch --output-lock-file)",
        file=sys.stderr,
    )
    raise SystemExit(1)

print(
    "PASS nix eval lock-readonly: every direct test evaluation is read-only "
    "and every path override carries the lock flag"
)
PY
