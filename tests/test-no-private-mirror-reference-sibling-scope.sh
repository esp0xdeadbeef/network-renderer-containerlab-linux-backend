#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-NO-PRIVATE-MIRROR-REFERENCE-SIBLING-SCOPE-001
# GAMP-SCOPE: runner-only; not SMT acceptance evidence
#
# THE SIBLING TREE IS THE SUBJECT, NOT ONLY THE GUARD'S OWN REPOSITORY.
#
# Each no-private guard lists a repository's published files with `git ls-files`
# and then searches them. `git ls-files` emits paths relative to the repository
# it was run in, so the search must run there too. The old spelling put the `cd`
# around only the file list:
#
#   ( cd "${repository}" && git ls-files -z ) | xargs ... rg ...
#
# so ripgrep ran in the caller's checkout with sibling-relative paths.
# `--no-messages` hid the misses, and a tracked sibling leak was invisible.
# That is the same weakened assertion that let run 46200038849 fail in CI while
# the local guard reported PASS: CI checked out the pinned sibling, whose
# scripts/controlled-document-language.sh carried the private name.
#
# This regression builds a scratch workspace with a TRACKED sibling leak,
# assembled at runtime so this file never spells the literal it forbids, and
# drives every copy of the guard in this repository. It also keeps the
# published-tree boundary: an untracked file is not published and must pass.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

shopt -s nullglob
guards=("${repo_root}"/tests/*no-private-mirror-reference.sh)
shopt -u nullglob

if (( ${#guards[@]} == 0 )); then
  echo "FAIL no-private-scan: no no-private-mirror-reference guard found" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

main="${tmp_dir}/network-main"
sibling="${tmp_dir}/network-sibling"

init_repo() {
  local repo="$1"
  mkdir -p "${repo}"
  git -C "${repo}" init -q
  git -C "${repo}" config user.email "no-private-scan-test@example.invalid"
  git -C "${repo}" config user.name "no-private scan test"
}

init_repo "${main}"
printf '%s\n' 'clean public tree' >"${main}/README.md"
git -C "${main}" add README.md
git -C "${main}" commit -qm "clean main"

init_repo "${sibling}"
printf '%s\n' 'clean public tree' >"${sibling}/README.md"
git -C "${sibling}" add README.md
git -C "${sibling}" commit -qm "clean sibling"

private="$(printf '%s-%s' network codex-agent)"

run_guard() {
  local guard="$1" out="$2"
  set +e
  SMS_TEST_REPO_ROOT="${main}" NETWORK_WORKSPACE_ROOT="${tmp_dir}" \
    bash "${guard}" >"${out}" 2>&1
  local rc=$?
  set -e
  return "${rc}"
}

for guard in "${guards[@]}"; do
  label="$(basename "${guard}")"

  # Positive control: a clean scratch workspace must pass, so the failure below
  # is the sibling hit and not a broken fixture.
  if ! run_guard "${guard}" "${tmp_dir}/clean.out"; then
    echo "FAIL no-private-scan ${label}: the guard rejected a clean workspace" >&2
    sed 's/^/  /' "${tmp_dir}/clean.out" >&2
    exit 1
  fi
  grep -qE '^PASS no-private-mirror-reference:' "${tmp_dir}/clean.out" || {
    echo "FAIL no-private-scan ${label}: no PASS line on a clean workspace" >&2
    sed 's/^/  /' "${tmp_dir}/clean.out" >&2
    exit 1
  }

  # A tracked sibling file is published, so it must fail the guard.
  printf '%s\n' "${private}" >"${sibling}/leak.txt"
  git -C "${sibling}" add leak.txt
  git -C "${sibling}" commit -qm "tracked sibling leak"

  if run_guard "${guard}" "${tmp_dir}/tracked.out"; then
    echo "FAIL no-private-scan ${label}: a tracked sibling leak was not reported" >&2
    sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
    exit 1
  fi
  grep -qF 'PRIVATE_REFERENCE: network-sibling/leak.txt' "${tmp_dir}/tracked.out" || {
    echo "FAIL no-private-scan ${label}: the hit was not attributed to the sibling" >&2
    sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
    exit 1
  }
  grep -qE '^FAIL no-private-mirror-reference: 1 private-name' "${tmp_dir}/tracked.out" || {
    echo "FAIL no-private-scan ${label}: the guard did not count exactly one hit" >&2
    sed 's/^/  /' "${tmp_dir}/tracked.out" >&2
    exit 1
  }

  git -C "${sibling}" rm -q leak.txt
  git -C "${sibling}" commit -qm "drop the tracked leak"

  # The published tree is tracked. An untracked scratch file must not turn the
  # guard red, or a developer's local note would be reported as a CI violation.
  printf '%s\n' "${private}" >"${sibling}/untracked.txt"
  if ! run_guard "${guard}" "${tmp_dir}/untracked.out"; then
    echo "FAIL no-private-scan ${label}: an unpublished file was reported" >&2
    sed 's/^/  /' "${tmp_dir}/untracked.out" >&2
    exit 1
  fi
  grep -qE '^PASS no-private-mirror-reference:' "${tmp_dir}/untracked.out" || {
    echo "FAIL no-private-scan ${label}: no PASS line for an untracked file" >&2
    sed 's/^/  /' "${tmp_dir}/untracked.out" >&2
    exit 1
  }
  rm -f "${sibling}/untracked.txt"
done

echo "PASS no-private-scan: every guard reports a tracked sibling leak and ignores an untracked file"
