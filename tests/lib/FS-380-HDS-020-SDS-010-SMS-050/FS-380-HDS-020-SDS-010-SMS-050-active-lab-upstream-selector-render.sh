#!/usr/bin/env bash
# GAMP-ID: FS-380-HDS-020-SDS-010-SMS-050
# GAMP-SCOPE: software-module-test
# GAMP-EXECUTION: live
#
# LIVE because it renders the ACTIVE lab: it reads network-labs/current-lab,
# and its own first assertion is that current-lab is selected to this row. On a
# checkout whose lab selection is something else it cannot run -- it printed
# `SKIP FS-380 ... current-lab selected SMT:FS-540-...`, and the matrix runner
# correctly treats a SKIP as a failure, because a skip that reads as green is
# how a suite claims coverage it does not have. Declaring the dependency is
# what makes the exclusion honest and keeps `run-one.sh` able to insist on a
# verdict for everything that does not declare it.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/canonical-bundle.sh"

labs_path="${NETWORK_LABS_PATH:-${NETWORK_INPUT_PATH_NETWORK_LABS:-}}"
if [[ -z "${labs_path}" && -d "${repo_root}/../network-labs/current-lab" ]]; then
  labs_path="$(cd "${repo_root}/../network-labs" && pwd)"
fi

cpm_path="${NETWORK_CPM_PATH:-${NETWORK_INPUT_PATH_NETWORK_CONTROL_PLANE_MODEL:-}}"
if [[ -z "${cpm_path}" && -d "${repo_root}/../network-control-plane-model" ]]; then
  cpm_path="$(cd "${repo_root}/../network-control-plane-model" && pwd)"
fi

# Last resort: resolve the sibling repositories from this flake's pinned inputs.
# CI checks out this repository only, so the sibling-directory layout above does
# not exist there. These are the same revisions flake.lock already pins.
if [[ -z "${labs_path}" || -z "${cpm_path}" ]]; then
  flake_root="$(realpath "${repo_root}")"
  input_err="$(mktemp)"
  if [[ -z "${labs_path}" ]]; then
    if ! labs_path="$(nix eval --no-write-lock-file --impure --raw --expr "(builtins.getFlake \"path:${flake_root}\").inputs.network-labs.outPath" 2>"${input_err}")"; then
      printf 'network-labs input resolution failed: %s\n' "$(tail -5 "${input_err}")" >&2
      labs_path=""
    fi
  fi
  if [[ -z "${cpm_path}" ]]; then
    if ! cpm_path="$(nix eval --no-write-lock-file --impure --raw --expr "(builtins.getFlake \"path:${flake_root}\").inputs.network-control-plane-model.outPath" 2>"${input_err}")"; then
      printf 'network-control-plane-model input resolution failed: %s\n' "$(tail -5 "${input_err}")" >&2
      cpm_path=""
    fi
  fi
  rm -f "${input_err}"
fi

if [[ -z "${labs_path}" || ! -f "${labs_path}/current-lab/metadata.nix" ]]; then
  printf 'resolved labs path: %s\n' "${labs_path:-<none>}" >&2
  echo "FAIL FS-380 active-lab CLAB render: missing network-labs current-lab" >&2
  exit 1
fi

if [[ -z "${cpm_path}" || ! -f "${cpm_path}/flake.nix" ]]; then
  echo "FAIL FS-380 active-lab CLAB render: missing network-control-plane-model path" >&2
  exit 1
fi

selection_ok="$(
  LABS_PATH="${labs_path}" nix eval --no-write-lock-file --impure --raw --expr '
    let current = import ((builtins.getEnv "LABS_PATH") + "/current-lab");
        selection = current.selection or { };
        selected =
          (
            (selection.layer or "") == "SIT"
            && (selection.selector or "") == "FS-380-HDS-020-SDS-010"
          )
          || (
            (selection.layer or "") == "SMT"
            && (selection.selector or "") == "internet-mode-verification"
          )
          || ((selection.traceId or "") == "FS-380-HDS-020-SDS-010-SMS-050");
    in if selected then "true" else "false"
  '
)"
selection_label="$(
  LABS_PATH="${labs_path}" nix eval --no-write-lock-file --impure --raw --expr '
    let current = import ((builtins.getEnv "LABS_PATH") + "/current-lab");
        selection = current.selection or { };
    in "${selection.layer or ""}:${selection.selector or ""}:${selection.traceId or ""}"
  '
)"
if [[ "${selection_ok}" != "true" ]]; then
  if [[ "${FS380_ACTIVE_LAB_REQUIRED:-0}" == "1" ]]; then
    echo "FAIL FS-380-HDS-020-SDS-010-SMS-050 active-lab CLAB render: current-lab must be selected to SIT FS-380-HDS-020-SDS-010 or SMT FS-380-HDS-020-SDS-010-SMS-050, got ${selection_label}" >&2
    exit 1
  fi
  echo "SKIP FS-380-HDS-020-SDS-010-SMS-050 active-lab CLAB render: current-lab selected ${selection_label}"
  exit 0
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

nix run --no-write-lock-file --show-trace "path:${cpm_path}#compile-and-build-control-plane-model" -- \
  "${labs_path}/current-lab/intent-s-router-clab.nix" \
  "${labs_path}/current-lab/inventory-s-router-clab.nix" \
  "${tmp_dir}/cpm.json" >/dev/null

nix eval --no-write-lock-file --impure --json --expr \
  "import ${labs_path}/current-lab/inventory-s-router-clab.nix" \
  >"${tmp_dir}/renderer-inventory.json"

emit_canonical_bundle "${tmp_dir}/cpm.json" "${tmp_dir}/bundle.json" "clab-fs380"

CLABGEN_RENDERER_INVENTORY_JSON="${tmp_dir}/renderer-inventory.json" \
  nix run --no-write-lock-file --show-trace "path:${repo_root}#generate-clab-config" -- \
    "${tmp_dir}/bundle.json" \
    "${tmp_dir}/fabric.clab.yml" \
    "${tmp_dir}/vm-bridges-generated.nix" >/dev/null

extract_node_block() {
  local node_name="$1"
  awk -v node_name="${node_name}" '
    $0 == "    " node_name ":" { in_node = 1; print; next }
    in_node && /^    [^ ].*:$/ { exit }
    in_node { print }
  ' "${tmp_dir}/fabric.clab.yml"
}

upstream_node_block="$(extract_node_block "mini-smt-internet-mode-verification-upstream-selector")"
if [[ -z "${upstream_node_block}" ]]; then
  upstream_node_block="$(extract_node_block "mini-smt-FS-380-HDS-020-SDS-010-SMS-050-upstream-selector")"
fi
upstream_node_flat="$(tr '\n' ' ' <<<"${upstream_node_block}" | sed -E 's/[[:space:]]+/ /g')"

policy_node_block="$(extract_node_block "mini-smt-internet-mode-verification-policy")"
if [[ -z "${policy_node_block}" ]]; then
  policy_node_block="$(extract_node_block "mini-smt-FS-380-HDS-020-SDS-010-SMS-050-policy")"
fi
policy_node_flat="$(tr '\n' ' ' <<<"${policy_node_block}" | sed -E 's/[[:space:]]+/ /g')"

require_line() {
  local expected="$1"
  if ! grep -Fq -- "${expected}" <<<"${upstream_node_flat}"; then
    echo "FAIL FS-380 active-lab CLAB render: missing upstream-selector command: ${expected}" >&2
    printf '%s\n' "${upstream_node_block}" >&2
    exit 1
  fi
}

require_policy_line() {
  local expected="$1"
  if ! grep -Fq -- "${expected}" <<<"${policy_node_flat}"; then
    echo "FAIL FS-380 active-lab CLAB render: missing policy-node command: ${expected}" >&2
    printf '%s\n' "${policy_node_block}" >&2
    exit 1
  fi
}

require_line "ip route replace table 1001 10.1.124.0/24 nexthop via 10.1.255.6 dev p1 onlink nexthop via 10.1.255.8 dev p2 onlink"
require_line "ip route replace table 1002 0.0.0.0/0 via 10.1.255.4 dev p0 onlink"
require_line "ip route replace table 1003 0.0.0.0/0 via 10.1.255.4 dev p0 onlink"
# FS-380-HDS-020-SDS-010-SMS-050: source-scoped rules when CPM provides source prefixes (current),
#           bare iif rules when source prefixes are unavailable (legacy).
# Either format is acceptable; grep -E covers both.
grep -qE "sh -c 'ip rule add (from [0-9a-fA-F.:]+/[0-9]+ )?iif p0 priority 1001 table 1001 2>/dev/null \|\| true'" <<<"${upstream_node_flat}" \
  || { echo "FAIL FS-380 active-lab CLAB render: missing upstream-selector source-rule for p0 table 1001" >&2; printf '%s\n' "${upstream_node_block}" >&2; exit 1; }
grep -qE "sh -c 'ip rule add (from [0-9a-fA-F.:]+/[0-9]+ )?iif p1 priority 1002 table 1002 2>/dev/null \|\| true'" <<<"${upstream_node_flat}" \
  || { echo "FAIL FS-380 active-lab CLAB render: missing upstream-selector source-rule for p1 table 1002" >&2; printf '%s\n' "${upstream_node_block}" >&2; exit 1; }
grep -qE "sh -c 'ip rule add (from [0-9a-fA-F.:]+/[0-9]+ )?iif p2 priority 1003 table 1003 2>/dev/null \|\| true'" <<<"${upstream_node_flat}" \
  || { echo "FAIL FS-380 active-lab CLAB render: missing upstream-selector source-rule for p2 table 1003" >&2; printf '%s\n' "${upstream_node_block}" >&2; exit 1; }

require_policy_line "sh -c 'ip route replace table 1002 10.1.124.0/24 via 10.1.255.2 dev p0 onlink 2>/dev/null || true'"
require_policy_line "sh -c 'ip -6 route replace table 1002 fd42:17c:50::/64 via fd42:17c:fe:0:0:0:0:2 dev p0 onlink 2>/dev/null || true'"

grep -E 'FS-380-HDS-020-SDS-010-SMS-050-lab-emulation-fake-provider:' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'clab.lab-emulation: fake-provider' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'clab.link.type: lab-emulation' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'clab.link.bridge: isp' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -E 'ip addr replace 10\.20\.0\.1/24 dev veth-[0-9a-f]{10}' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'udhcpd /run/udhcpd/fake-provider.conf' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'ip saddr 10.20.0.0/24 masquerade' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'ip addr replace 10.20.0.20/24 dev u0' "${tmp_dir}/fabric.clab.yml" >/dev/null
grep -F 'ip route replace default via 10.20.0.1 dev u0 onlink' "${tmp_dir}/fabric.clab.yml" >/dev/null
if grep -F 'udhcpc -b -i u0' "${tmp_dir}/fabric.clab.yml" >/dev/null; then
  echo "FAIL FS-380 active-lab CLAB render: u0 must use explicit fake-provider client binding, not generic DHCP" >&2
  exit 1
fi

python3 - "${tmp_dir}/vm-bridges-generated.nix" <<'PY'
import json
import re
import sys
from pathlib import Path

bridges = Path(sys.argv[1]).read_text()
quote = chr(39) * 2
artifact_match = re.search(
    r"labEmulationArtifacts = builtins\.fromJSON " + quote + r"\n(.*?)\n  " + quote + ";",
    bridges,
    re.S,
)
if not artifact_match:
    raise SystemExit("missing labEmulationArtifacts JSON")
artifacts = json.loads(artifact_match.group(1))
assert len(artifacts) == 1, artifacts
artifact = artifacts[0]
assert artifact["providerEmulationMode"] == "fake-provider", artifact
assert artifact.get("name") in (None, "fs380-internet-mode-provider"), artifact
assert artifact["scope"] == "harness", artifact
assert artifact["harnessScoped"] is True, artifact
assert artifact["handoffVlan"] == 11, artifact
assert artifact["liveUpstreamVlan"] == 4, artifact
assert artifact["liveUpstreamReachability"] == {"vlan": 4}, artifact
assert artifact["dhcp4"]["address"] == "10.20.0.1/24", artifact
assert artifact["dhcp4"]["router"] == "10.20.0.1", artifact
assert artifact["dhcp4"]["clientAddress"] == "10.20.0.20", artifact
assert artifact["dhcp4"]["rangeStart"] == "10.20.0.20", artifact
assert artifact["dhcp4"]["rangeEnd"] == "10.20.0.99", artifact
assert artifact["dhcp4"]["sourcePrefix"] == "10.20.0.0/24", artifact
assert artifact["nat44"] == {"enabled": True, "sourcePrefix": "10.20.0.0/24"}, artifact

bridge_match = re.search(
    r"bridgeNetworks = builtins\.fromJSON " + quote + r"\n(.*?)\n  " + quote + ";",
    bridges,
    re.S,
)
if not bridge_match:
    raise SystemExit("missing bridgeNetworks JSON")
bridge_networks = json.loads(bridge_match.group(1))
assert bridge_networks["isp"]["mode"] == "vlan", bridge_networks
assert bridge_networks["isp"]["vlan"] == 4, bridge_networks
PY

echo "PASS FS-380 active-lab CLAB upstream-selector render"
