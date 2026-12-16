#!/usr/bin/env bash
# GAMP-SCOPE: library helper for CLAB example topology assertions; not a test entrypoint
set -euo pipefail
repo_root="${repo_root:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

assert_node_exec() {
  local mode="$1"
  local topology="$2"
  local node="$3"
  local needle="$4"
  local system

  case "$(uname -m)" in
    x86_64) system="x86_64-linux" ;;
    aarch64|arm64) system="aarch64-linux" ;;
    *) echo "unsupported test host architecture: $(uname -m)" >&2; return 1 ;;
  esac

  nix shell --no-write-lock-file --inputs-from "${repo_root}" --impure \
    --expr "(builtins.getFlake (toString ${repo_root})).inputs.nixpkgs.legacyPackages.${system}.python3.withPackages (ps: [ ps.pyyaml ])" \
    -c \
    python3 "${repo_root}/tests/lib/clab_yaml/assert_node_exec.py" \
      "${mode}" "${topology}" "${node}" "${needle}"
}

clab_yaml_self_test() {
  local tmp
  tmp="$(mktemp -d)"
  cat >"${tmp}/topology.yml" <<'YAML'
topology:
  nodes:
    node-a:
      exec:
        - echo alpha
YAML
  assert_node_exec contains "${tmp}/topology.yml" node-a "echo alpha"
  assert_node_exec matches "${tmp}/topology.yml" node-a 'echo (alpha|beta)'
  if ( assert_node_exec contains "${tmp}/topology.yml" node-a "echo missing" ) >/dev/null 2>&1; then
    rm -rf "${tmp}"
    echo "FAIL clab-yaml helper accepted a missing exec needle" >&2
    return 1
  fi
  if ( assert_node_exec contains "${tmp}/topology.yml" missing-node "echo alpha" ) >/dev/null 2>&1; then
    rm -rf "${tmp}"
    echo "FAIL clab-yaml helper accepted a missing node" >&2
    return 1
  fi
  rm -rf "${tmp}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  clab_yaml_self_test
  echo "PASS clab-yaml helper"
fi
