#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-NIX-EVAL-LOCK-READONLY-001
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# Every direct flake-evaluating `nix` command in the test layer must carry
# --no-write-lock-file, not only `nix eval`.
#
# The CI workflow installs a wrapper that adds the flag to every flake-evaluating
# command, and the post-run step asserts the checkout's flake.lock was not
# rewritten. Both are necessary, but neither covers a focused local run: a test
# started with `bash tests/run-one.sh ...` uses the real nix, so a path flake or
# an override-input path can resolve inputs from the warm cache and refresh the
# tracked lock before the post-run assertion ever sees it. `nix build`, `nix
# run`, `nix shell`, `nix develop` and `nix flake` evaluate the same flake graph
# as `nix eval`; they are not exempt from the invariant.
#
# `nix flake update`/`nix flake lock` reject --no-write-lock-file, so those may
# only write to a scratch --output-lock-file, never the tracked lock.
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

# THE HARNESS IS NOT ONLY UNDER tests/ AND scripts/. The root-level entrypoints
# (`run-clab-generator.sh`, `run-all-inputs-clab-generator.sh`, `start-vm.sh`)
# evaluate path flakes too; a tests/scripts-only scan left their calls
# unguarded even though they run the same renderer from the same checkout.
# Include every tracked root-level shell/Python file; subdirectories still come
# from the two owned trees.
tracked = subprocess.check_output(["git", "ls-files"], text=True, cwd=root).splitlines()
paths = [
    root / p
    for p in tracked
    if (p.startswith(("tests/", "scripts/")) or "/" not in p)
    # The offline archive helper is executable but has no extension; it is a
    # test-layer nix caller too, so it belongs in the scan.
    and (p.endswith((".sh", ".py")) or p.startswith("tests/lib/bin/"))
    and p not in exempt
]

# A line whose first token is one of these describes a command or searches
# for its text; it is not an execution of that command. Diagnostics and
# `grep 'nix run ...' file` are the two forms that occur in this test tree.
non_execution_prefixes = {
    "echo", "printf", "fail", "pass", "note", "info", "warn",
    "grep", "rg", "sed", "awk", "test", "case",
}
command_re = re.compile(
    r"(?<![A-Za-z0-9_-])nix\s+(?:eval|build|run|shell|develop|flake)"
    r"(?![A-Za-z0-9_.-])"
)
write_re = re.compile(
    r"(?<![A-Za-z0-9_-])nix\s+flake\s+(?:update|lock)(?![A-Za-z0-9_.-])"
)
py_nix_command_re = re.compile(
    r"\[\s*[\"']nix[\"']\s*,\s*[\"']"
    r"(?:eval|build|run|shell|develop|flake)[\"']"
)
override_re = re.compile(r"(?<![A-Za-z0-9_-])--override-input(?:=|\s)")
output_lock_re = re.compile(
    r"--output-lock-file(?:=|\s+)(?:\"([^\"]+)\"|'([^']+)'|([^\s;]+))"
)

missing_invocations = []
unsafe_writes = []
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
        if first in non_execution_prefixes:
            continue
        if first in ("if", "elif"):
            words = [word for word in stripped.split()[1:3] if word != "!"]
            if words and words[0] in {"grep", "rg", "test", "[", "[["}:
                continue

        targets = [
            next(group for group in match.groups() if group)
            for match in output_lock_re.finditer(line)
        ]
        writable_targets = [
            target
            for target in targets
            if target == "flake.lock" or target.endswith("/flake.lock")
        ]
        has_write = bool(write_re.search(line))
        if has_write:
            # update/lock do not accept --no-write-lock-file; the only safe
            # spelling is a scratch --output-lock-file.
            if not targets or writable_targets:
                unsafe_writes.append(f"{path.relative_to(root)}:{lineno}: {stripped}")
            continue

        has_command = bool(command_re.search(line) or py_nix_command_re.search(line))
        if has_command and "--no-write-lock-file" not in line and "--output-lock-file" not in line:
            missing_invocations.append(f"{path.relative_to(root)}:{lineno}: {stripped}")

        # A path override is the other evaluation that can write the tracked
        # lock. The flag or a scratch output lock is required here too. Require
        # an actual nix command on the line: `case ... --override-input=*)` is
        # argument parsing, not an evaluation.
        if has_command and override_re.search(line) and "--no-write-lock-file" not in line:
            safe = bool(targets) and not writable_targets
            if not safe:
                unsafe_overrides.append(f"{path.relative_to(root)}:{lineno}: {stripped}")

if missing_invocations:
    print(
        "FAIL nix eval lock-readonly: a direct nix invocation can refresh flake.lock:",
        file=sys.stderr,
    )
    for item in missing_invocations:
        print(f"  {item}", file=sys.stderr)
    print(
        "  add --no-write-lock-file, or call a helper that does",
        file=sys.stderr,
    )
    raise SystemExit(1)

if unsafe_writes:
    print(
        "FAIL nix eval lock-readonly: flake update/lock does not write a scratch lock:",
        file=sys.stderr,
    )
    for item in unsafe_writes:
        print(f"  {item}", file=sys.stderr)
    print(
        "  use a non-tracked --output-lock-file",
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
