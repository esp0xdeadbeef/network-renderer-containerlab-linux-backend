#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-020-SDS-010-SMS-060
# GAMP-SCOPE: software-module-test
set -euo pipefail

# The route-authority case renders the example through `render_clab_example`.
# That function is called from a context that captures its exit status
# (`... || render_rc=$?`), and bash disables `set -e` for the whole function
# body in that context. Unless every step checks its own status, a compile or
# bundle-release failure falls through to `generate-clab-config` with an empty
# bundle, and the case reports "solver input is empty" instead of the failing
# upstream step. This case seeds a compile failure and requires the helper to
# stop there without invoking the renderer on an empty bundle.

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/render-clab-example.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

lab_root="${tmp_dir}/labs"
mkdir -p "${lab_root}/examples/single-wan"
printf 'throw "deliberate compile failure"\n' >"${lab_root}/examples/single-wan/intent.nix"
printf '{ }\n' >"${lab_root}/examples/single-wan/inventory-clab.nix"

render_log="${tmp_dir}/render.log"
render_rc=0
NETWORK_INPUT_PATH_NETWORK_LABS="${lab_root}" \
  render_clab_example single-wan "${tmp_dir}" >"${render_log}" 2>&1 || render_rc=$?

if [[ "${render_rc}" == "0" ]]; then
  printf 'FAIL %s: render helper returned success for a failed compile\n' \
    "FS-310-HDS-020-SDS-010-SMS-060" >&2
  cat "${render_log}" >&2
  exit 1
fi

if ! grep -Fq "deliberate compile failure" "${render_log}"; then
  printf 'FAIL %s: render helper did not surface the failing compile step\n' \
    "FS-310-HDS-020-SDS-010-SMS-060" >&2
  cat "${render_log}" >&2
  exit 1
fi

if grep -Fq "solver input is empty" "${render_log}"; then
  printf 'FAIL %s: render helper masked the compile failure and invoked the renderer on an empty bundle\n' \
    "FS-310-HDS-020-SDS-010-SMS-060" >&2
  cat "${render_log}" >&2
  exit 1
fi

if [[ -s "${tmp_dir}/fabric.clab.yml" ]]; then
  printf 'FAIL %s: render helper emitted a topology after a failed compile\n' \
    "FS-310-HDS-020-SDS-010-SMS-060" >&2
  exit 1
fi

printf 'PASS %s: compile failure is propagated before rendering and no topology is emitted\n' \
  "FS-310-HDS-020-SDS-010-SMS-060"
