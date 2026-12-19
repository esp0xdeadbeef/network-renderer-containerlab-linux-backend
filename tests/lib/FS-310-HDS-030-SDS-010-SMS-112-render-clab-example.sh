#!/usr/bin/env bash
# GAMP-SCOPE: library helper that compiles and renders a CLAB example; not a test entrypoint
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${repo_root}/tests/lib/input-path.sh"
source "${repo_root}/tests/lib/canonical-bundle.sh"

fail() { echo "$*" >&2; exit 1; }
pass() { echo "PASS $*"; }

render_clab_example() {
  local example_name="$1"
  local tmp_dir="$2"

  local labs_path
  labs_path="$(resolve_input_path network-labs)" || return 1

  local example_dir
  example_dir="$(resolve_labs_model_dir "${labs_path}" "${example_name}")" || return 1
  local intent_path="${example_dir}/intent.nix"
  local inventory_path="${example_dir}/inventory-clab.nix"
  local resolved_inventory_path="${tmp_dir}/inventory-clab-resolved.nix"

  [[ -f "${intent_path}" ]] || fail "missing intent: ${intent_path}"
  [[ -f "${inventory_path}" ]] || fail "missing inventory-clab: ${inventory_path}"

  if [[ -f "${example_dir}/getResolvedInventory.nix" ]]; then
    cat >"${resolved_inventory_path}" <<EOF
import ${example_dir}/getResolvedInventory.nix { renderer = "clab"; }
EOF
    inventory_path="${resolved_inventory_path}"
  fi

  # Compile through this repository's pinned control-plane-model input, so the
  # CPM and the canonical bundle release below use one lock graph. The caller
  # captures this function's status (`... || render_rc=$?`), which disables
  # `set -e` for the whole body; every step therefore checks its own status.
  # A failed compile must stop here, not fall through to the renderer with an
  # empty cpm.json.
  if ! REPO_ROOT="${repo_root}" INTENT_PATH="${intent_path}" INVENTORY_PATH="${inventory_path}" \
    nix eval --no-write-lock-file --impure --json --expr '
      let
        flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
        system = builtins.currentSystem;
        cpm = flake.inputs.network-control-plane-model.lib.${system}.compileAndBuild {
          input = import (builtins.getEnv "INTENT_PATH");
          inventory = import (builtins.getEnv "INVENTORY_PATH");
        };
      in
        cpm
    ' >"${tmp_dir}/cpm.json"; then
    echo "render_clab_example: control-plane model compile failed for ${example_name}" >&2
    return 1
  fi

  if [[ ! -s "${tmp_dir}/cpm.json" ]]; then
    echo "render_clab_example: control-plane model compile produced no output for ${example_name}" >&2
    return 1
  fi

  (
    set -e
    cd "${repo_root}"
    nix eval --no-write-lock-file --impure --json --expr \
      "import ${inventory_path}" \
      >"${tmp_dir}/renderer-inventory.json"

    emit_canonical_bundle "${tmp_dir}/cpm.json" "${tmp_dir}/bundle.json" "clab-example-${example_name}"

    [[ -s "${tmp_dir}/bundle.json" ]] || {
      echo "render_clab_example: canonical bundle release produced no output for ${example_name}" >&2
      exit 1
    }

    CLABGEN_RENDERER_INVENTORY_JSON="${tmp_dir}/renderer-inventory.json" \
      nix run --no-write-lock-file --show-trace "path:${repo_root}#generate-clab-config" -- \
        "${tmp_dir}/bundle.json" \
        "${tmp_dir}/fabric.clab.yml" \
        "${tmp_dir}/vm-bridges-generated.nix" >/dev/null
  ) || {
    echo "render_clab_example: rendering ${example_name} failed" >&2
    return 1
  }
}

node_block() {
  local topology="$1"
  local node="$2"

  awk -v node="    ${node}:" '
    $0 == node { in_node = 1; print; next }
    in_node && /^    [^ ].*:$/ { exit }
    in_node { print }
  ' "${topology}"
}

assert_node_contains() {
  local topology="$1"
  local node="$2"
  local needle="$3"
  local block

  block="$(node_block "${topology}" "${node}")"

  if ! grep -Fq -- "${needle}" <<<"${block}"; then
    echo "missing in ${node}: ${needle}" >&2
    echo "--- ${node} ---" >&2
    printf '%s\n' "${block}" >&2
    exit 1
  fi
}

assert_node_matches() {
  local topology="$1"
  local node="$2"
  local regex="$3"
  local block

  block="$(node_block "${topology}" "${node}")"

  if ! REGEX="${regex}" perl -0ne 'exit($_ =~ /$ENV{REGEX}/m ? 0 : 1)' <<<"${block}"; then
    echo "missing in ${node}: regex ${regex}" >&2
    echo "--- ${node} ---" >&2
    printf '%s\n' "${block}" >&2
    exit 1
  fi
}

assert_topology_contains() {
  local topology="$1"
  local needle="$2"

  grep -Fq -- "${needle}" "${topology}" || fail "missing topology text: ${needle}"
}

assert_topology_absent() {
  local topology="$1"
  local needle="$2"

  if grep -Fq -- "${needle}" "${topology}"; then
    fail "unexpected topology text: ${needle}"
  fi
}

render_clab_example_self_test() {
  local tmp_dir fake_bin labs out fail_out
  tmp_dir="$(mktemp -d)"
  cat >"${tmp_dir}/topology.yml" <<'YAML'
topology:
  nodes:
    node-a:
      exec:
        - echo alpha
    node-b:
      exec:
        - echo beta
YAML
  assert_node_contains "${tmp_dir}/topology.yml" node-a "echo alpha"
  assert_node_contains "${tmp_dir}/topology.yml" node-b "echo beta"
  assert_node_matches "${tmp_dir}/topology.yml" node-a 'echo (alpha|gamma)'
  assert_topology_contains "${tmp_dir}/topology.yml" "topology:"
  assert_topology_absent "${tmp_dir}/topology.yml" "missing-marker"
  if ( assert_node_contains "${tmp_dir}/topology.yml" node-a "echo missing" ) >/dev/null 2>&1; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper accepted a missing node assertion" >&2
    return 1
  fi
  if ( assert_topology_absent "${tmp_dir}/topology.yml" "echo alpha" ) >/dev/null 2>&1; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper accepted an unexpected topology assertion" >&2
    return 1
  fi

  fake_bin="${tmp_dir}/bin"
  labs="${tmp_dir}/labs"
  out="${tmp_dir}/out"
  fail_out="${tmp_dir}/fail-out"
  mkdir -p "${fake_bin}" "${labs}/examples/test-example" "${out}" "${fail_out}"
  printf '{ }\n' >"${labs}/examples/test-example/intent.nix"
  printf '{ }\n' >"${labs}/examples/test-example/inventory-clab.nix"
  cat >"${fake_bin}/nix" <<'NIX'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${FAKE_NIX_LOG:?}"
joined=" $* "
if [[ "$joined" == *"compileAndBuild"* ]]; then
  if [[ "${FAKE_NIX_COMPILE_FAIL:-0}" == "1" ]]; then
    echo "fake compile failure" >&2
    exit 42
  fi
  printf '{"control_plane_model":{"data":{}}}\n'
  exit 0
fi
if [[ "$joined" == *"inventory-clab.nix"* ]]; then
  printf '{}\n'
  exit 0
fi
if [[ "$joined" == *"realization.lib.realize"* ]]; then
  printf '{"kind":"network-realization-bundle","bundleIdentity":"fake","validation":{"valid":true,"artifactIdentity":"fake"},"canonical":{}}\n'
  exit 0
fi
if [[ "${1:-}" == "run" ]]; then
  for arg in "$@"; do
    case "${arg}" in
      *.clab.yml)
        printf 'topology:\n  nodes:\n    fake-node:\n      exec:\n        - echo rendered\n' >"${arg}"
        ;;
      *vm-bridges-generated.nix)
        printf '{ }\n' >"${arg}"
        ;;
    esac
  done
  exit 0
fi
echo "unexpected fake nix invocation: $*" >&2
exit 1
NIX
  chmod +x "${fake_bin}/nix"

  if ! PATH="${fake_bin}:${PATH}" \
    NETWORK_INPUT_PATH_NETWORK_LABS="${labs}" \
    FAKE_NIX_LOG="${tmp_dir}/nix-success.log" \
    render_clab_example test-example "${out}"; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper failed the controlled render path" >&2
    return 1
  fi
  [[ -s "${out}/fabric.clab.yml" ]] \
    || { rm -rf "${tmp_dir}"; echo "FAIL render-clab-example helper produced no topology" >&2; return 1; }
  assert_node_contains "${out}/fabric.clab.yml" fake-node "echo rendered"
  grep -Fq 'compileAndBuild' "${tmp_dir}/nix-success.log" \
    || { rm -rf "${tmp_dir}"; echo "FAIL render-clab-example helper skipped CPM compile" >&2; return 1; }
  grep -Fq 'realization.lib.realize' "${tmp_dir}/nix-success.log" \
    || { rm -rf "${tmp_dir}"; echo "FAIL render-clab-example helper skipped canonical release" >&2; return 1; }
  grep -Fq 'generate-clab-config' "${tmp_dir}/nix-success.log" \
    || { rm -rf "${tmp_dir}"; echo "FAIL render-clab-example helper skipped renderer invocation" >&2; return 1; }

  if PATH="${fake_bin}:${PATH}" \
    NETWORK_INPUT_PATH_NETWORK_LABS="${labs}" \
    FAKE_NIX_LOG="${tmp_dir}/nix-fail.log" \
    FAKE_NIX_COMPILE_FAIL=1 \
    render_clab_example test-example "${fail_out}" >/dev/null 2>&1; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper accepted a failed CPM compile" >&2
    return 1
  fi
  if [[ ! -f "${tmp_dir}/nix-fail.log" ]] \
    || ! grep -Fq 'compileAndBuild' "${tmp_dir}/nix-fail.log"; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper did not attempt the failing CPM compile" >&2
    return 1
  fi
  if grep -Fq 'generate-clab-config' "${tmp_dir}/nix-fail.log"; then
    rm -rf "${tmp_dir}"
    echo "FAIL render-clab-example helper invoked the renderer after a failed CPM compile" >&2
    return 1
  fi
  rm -rf "${tmp_dir}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  render_clab_example_self_test
  echo "PASS render-clab-example helper"
fi
