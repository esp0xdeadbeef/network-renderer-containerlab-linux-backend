#!/usr/bin/env bash
# FS IDs: FS-110 FS-150 FS-161 FS-168 FS-169 FS-230 FS-310 FS-315 FS-320 FS-321 FS-770 FS-780 FS-860 FS-870 FS-970
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"
tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/clab-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

example="${network_labs_root}/examples/single-wan-uplink-static-egress"
bundle="${tmp}/bundle.json"
build_example_bundle "$example" "$bundle" "lab-host"

run_clab() {
  local topo="$1" bridges="$2"
  ( cd "$repo_root" && nix run --extra-experimental-features 'nix-command flakes' --no-write-lock-file "path:${repo_root}#generate-clab-config" -- "$bundle" "$topo" "$bridges" )
}

mkdir -p "${tmp}/run-a" "${tmp}/run-b"
run_clab "${tmp}/run-a/fabric.yml" "${tmp}/run-a/bridges.nix" >"${tmp}/run-a/log" 2>"${tmp}/run-a/err"
run_clab "${tmp}/run-b/fabric.yml" "${tmp}/run-b/bridges.nix" >"${tmp}/run-b/log" 2>"${tmp}/run-b/err"

python3 - "${tmp}/run-a/fabric.yml" "${tmp}/run-b/fabric.yml" "${tmp}/run-a/bridges.nix" "${tmp}/run-b/bridges.nix" <<'PY'
import pathlib, re, sys
fa, fb, ba, bb = [pathlib.Path(p) for p in sys.argv[1:5]]
a = fa.read_text(); b = fb.read_text()
def topology_part(t):
    marker = "# fabric.clab.yml\n"
    idx = t.find(marker)
    return t[idx:] if idx >= 0 else t
assert topology_part(a) == topology_part(b), "CLAB topology is not deterministic"
assert ba.read_text() == bb.read_text(), "CLAB bridge plan is not deterministic"
nodes = re.findall(r"^    ([A-Za-z0-9_.-]+):\n      kind: (linux|bridge)$", a, re.M)
linux = [n for n, k in nodes if k == "linux"]
bridges = [n for n, k in nodes if k == "bridge"]
assert len(linux) == 7, f"expected 7 rendered router containers, got {linux}"
assert "br-uplink0" in bridges, f"missing uplink bridge node: {bridges}"
assert "clab.interface.map" in a and "clab.exec.command.count" in a, "rendered node is missing interface audit or exec materialization"
assert "br-uplink0" in ba.read_text() and "bridgeNetworks" in ba.read_text(), "bridge plan missing host bridge network"
PY

# A raw CPM payload is not a canonical renderer input and must fail closed.
nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file \
  --override-input network-labs "path:${network_workspace_root}/network-labs" \
  --override-input network-forwarding-model "path:${network_workspace_root}/network-forwarding-model" \
  --override-input network-compiler "path:${network_workspace_root}/network-compiler" \
  "path:${network_workspace_root}/network-control-plane-model#lib.x86_64-linux" --apply '
    lib: lib.compileAndBuildFromPaths {
      inputPath = "/home/deadbeef/github/network-labs/examples/single-wan-uplink-static-egress/intent.nix";
      inventoryPath = "/home/deadbeef/github/network-labs/examples/single-wan-uplink-static-egress/inventory-nixos.nix";
    }
  ' > "${tmp}/raw-cpm.json" 2>/dev/null
if ( cd "$repo_root" && nix run --extra-experimental-features 'nix-command flakes' --no-write-lock-file "path:${repo_root}#generate-clab-config" -- "${tmp}/raw-cpm.json" "${tmp}/bad.yml" "${tmp}/bad.nix" ) >"${tmp}/raw.log" 2>&1; then
  echo "FAIL clab contract: raw CPM payload was accepted" >&2
  exit 1
fi
[[ ! -s "${tmp}/bad.yml" ]] || { echo "FAIL clab contract: raw CPM produced topology output" >&2; exit 1; }
echo "PASS clab render contract (7 containers, deterministic topology/bridges, canonical input only, raw CPM rejected)"
