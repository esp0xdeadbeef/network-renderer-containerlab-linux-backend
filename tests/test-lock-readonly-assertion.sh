#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-LOCK-READONLY-ASSERTION-001
set -euo pipefail
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# The post-run `Assert no test rewrote a flake.lock` step is the gate that makes
# the path-input-override rule observable. It lives in the workflow YAML, so the
# only thing exercising it until now was a real CI run.
#
# The same invariant has a second run-time owner: the flake-drift gate's
# `Assert the drift gate left flake.lock as committed` step. That job rewrote the
# tracked lock in run 46285581792 with a bare `nix flake update`, so its checkout
# is asserted directly instead of trusting only the static command gate.
#
# Two spellings of a lock write were invisible to the test gate:
#
#   * `git diff -- flake.lock` compares the worktree with the INDEX, so a test
#     that staged a rewritten lock was reported as clean;
#   * `git ls-files --others --exclude-standard` omits ignored files, and three
#     repositories in this fleet gitignore flake.lock at some revisions, so a
#     lock generated in such a sibling checkout was reported as clean too.
#
# This extracts both steps from the owning workflow and runs them against
# scratch git checkouts. No nix process and no network are needed: the assertion
# is about git state, which is the layer that owns the check.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workflow="${repo_root}/.github/workflows/tests-matrix.yml"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

check_test="${tmp_dir}/check-test-lock.sh"
check_drift="${tmp_dir}/check-drift-lock.sh"
python3 - "${workflow}" "${tmp_dir}" <<'PY'
import pathlib
import re
import sys
import textwrap

workflow, out_dir = map(pathlib.Path, sys.argv[1:3])
lines = workflow.read_text().splitlines()

# THE ASSERTION LIVES IN TWO LAYERS. The test job checks the checkout after the
# suites; the drift gate checks the job that wrote the tracked lock in run
# 46285581792. Both are extracted so a change to either YAML block is exercised,
# not only the copy under tests/.
targets = {
    "test": (
        '      - name: "Assert no test rewrote a flake.lock"',
        "the post-run test assertion",
    ),
    "drift": (
        '      - name: "Assert the drift gate left flake.lock as committed"',
        "the drift gate's post-run assertion",
    ),
}

# LINE PARSE, NOT A REGEX OVER THE FILE. The previous pattern combined a lazy
# `.*?` with an end-of-input lookahead, which backtracks exponentially as the
# workflow grows; it hung this test instead of failing it.
def is_boundary(line):
    return line.startswith('      - name:') or re.match(r'^  [a-z][a-z-]*:', line)

for label, (target, description) in targets.items():
    try:
        start = lines.index(target)
    except ValueError:
        raise SystemExit(
            f"cannot find {description} in .github/workflows/tests-matrix.yml"
        )

    run_at = None
    for i in range(start + 1, len(lines)):
        if lines[i] == '        run: |':
            run_at = i
            break
        if is_boundary(lines[i]):
            break
    if run_at is None:
        raise SystemExit(
            f"cannot find the run block of {description} in "
            ".github/workflows/tests-matrix.yml"
        )

    end = len(lines)
    for i in range(run_at + 1, len(lines)):
        if is_boundary(lines[i]):
            end = i
            break
    (out_dir / f"check-{label}-lock.sh").write_text(
        textwrap.dedent("\n".join(lines[run_at + 1:end])) + "\n"
    )
PY

workspace="${tmp_dir}/workspace"
main="${workspace}/network-main"
sibling="${workspace}/network-sibling"

reset_repos() {
  rm -rf "${workspace}"
  mkdir -p "${main}" "${sibling}"
  local repo
  for repo in "${main}" "${sibling}"; do
    git -C "${repo}" init -q
    git -C "${repo}" config user.email "lock-readonly-test@example.invalid"
    git -C "${repo}" config user.name "lock-readonly test"
  done
  printf '%s\n' '{"nodes":{}}' >"${main}/flake.lock"
  mkdir -p "${main}/tests/fixtures/nested"
  printf '%s\n' '{"nodes":{"nested":{}}}' >"${main}/tests/fixtures/nested/flake.lock"
  git -C "${main}" add flake.lock tests/fixtures/nested/flake.lock
  git -C "${main}" commit -qm "tracked locks"
  printf '%s\n' 'flake.lock' >"${sibling}/.gitignore"
  git -C "${sibling}" add .gitignore
  git -C "${sibling}" commit -qm "ignore lock"
}

run_check() {
  local check="$1" label="$2" expected="$3"
  local rc
  set +e
  GITHUB_WORKSPACE="${main}" bash "${check}" >"${tmp_dir}/output" 2>&1
  rc=$?
  set -e
  if [[ "${expected}" == pass ]]; then
    if (( rc != 0 )); then
      echo "FAIL lock-readonly ${label}: expected PASS, got exit ${rc}" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -qE '^PASS (LOCK-READONLY|DRIFT-LOCK-READONLY)' "${tmp_dir}/output" || {
      echo "FAIL lock-readonly ${label}: no PASS lock-readonly line" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
  else
    if (( rc == 0 )); then
      echo "FAIL lock-readonly ${label}: lock write was not detected" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    fi
    grep -qE '(a test|the drift gate) wrote flake\.lock' "${tmp_dir}/output" || {
      echo "FAIL lock-readonly ${label}: failure did not come from the lock assertion" >&2
      sed 's/^/  /' "${tmp_dir}/output" >&2
      exit 1
    }
  fi
}

# BOTH LAYERS SEE THE SAME FIXTURES. A lock write the test gate catches but the
# drift gate misses (or the reverse) is a hole in the layer that did not catch it.
run_both() {
  local label="$1" expected="$2"
  run_check "${check_test}" "test: ${label}" "${expected}"
  run_check "${check_drift}" "drift: ${label}" "${expected}"
}

reset_repos
run_both "clean checkouts" pass

printf '%s\n' '{"nodes":{"worktree":{}}}' >"${main}/flake.lock"
run_both "unstaged tracked lock" fail
git -C "${main}" checkout -q HEAD -- flake.lock

printf '%s\n' '{"nodes":{"staged":{}}}' >"${main}/flake.lock"
git -C "${main}" add flake.lock
run_both "staged tracked lock" fail
git -C "${main}" reset -q HEAD -- flake.lock
git -C "${main}" checkout -q HEAD -- flake.lock

# A fixture flake is a flake too. A root-only pathspec misses a lock written
# beside a nested flake, which is exactly where an override-input path can point.
printf '%s\n' '{"nodes":{"nested-worktree":{}}}' >"${main}/tests/fixtures/nested/flake.lock"
run_both "nested tracked lock" fail
git -C "${main}" checkout -q HEAD -- tests/fixtures/nested/flake.lock

printf '%s\n' '{"nodes":{"ignored":{}}}' >"${sibling}/flake.lock"
run_both "untracked ignored sibling lock" fail
rm -f "${sibling}/flake.lock"

mkdir -p "${sibling}/tests/fixtures/nested"
printf '%s\n' '{"nodes":{"ignored-nested":{}}}' >"${sibling}/tests/fixtures/nested/flake.lock"
run_both "untracked ignored nested sibling lock" fail
rm -f "${sibling}/tests/fixtures/nested/flake.lock"

run_both "clean checkouts after recovery" pass

echo "PASS lock-readonly assertion: test and drift gates reject staged and ignored lock writes"
