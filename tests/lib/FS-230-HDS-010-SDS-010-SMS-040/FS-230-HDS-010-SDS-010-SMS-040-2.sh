#!/usr/bin/env bash
set -euo pipefail
# GAMP-ID: FS-230-HDS-010-SDS-010-SMS-040
# GAMP-SCOPE: software-module-test

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/canonical-bundle.sh"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

REPO_ROOT="${repo_root}" TEST_TMP_DIR="${tmp_dir}" PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
from __future__ import annotations

import copy
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

from clabgen.models import InterfaceModel, NodeModel
from clabgen.s88.CM.cpm_firewall_rules import rules_for_cpm_rule
from clabgen.s88.CM.fs370_forwarding_validation import (
    validate_fs370_forwarding_commands,
)
from clabgen.s88.CM.linux_routes import _render_runtime_delegated_routes
from clabgen.s88.site.interface_model import _dict_list
from clabgen.s88.site.node_runtime import _protected_runtime_binds


SOURCE = "/run/secrets/lab-dmz-ipv6-prefix"
RUNTIME_DESTINATION = {
    "sourceClass": "protected",
    "source": "intent-routed-prefix",
    "sourceFile": SOURCE,
    "prefixName": "dmz-public",
    "interfaceIdentifier": "0:0:0:0:0:0:0:4242",
    "delegatedPrefixLength": 48,
    "perTenantPrefixLength": 64,
    "slot": 2,
    "targetPrefixLength": 128,
}
RULE = {
    "action": "accept",
    "relationId": "allow-wan-to-nebula-ipv6",
    "fromInterface": "ppp0",
    "toInterface": "core",
    "trafficType": "public-ingress",
    "returnBehavior": "stateful-return",
    "translationMode": "none",
    "sourcePreservation": "preserve-source",
    "destinationTranslation": False,
    "matches": [{"family": "ipv6", "proto": "udp", "dports": [4242]}],
    "destinationPrefixes": [],
    "destinationRuntimeAddresses": [RUNTIME_DESTINATION],
}


commands = rules_for_cpm_rule(RULE)
assert len(commands) == 1, commands
command = commands[0]
assert "clab-protected-ipv6-materializer" in command
assert shlex.quote(SOURCE) in command
assert "--interface-identifier" in command
assert "meta nfproto ipv6" in command
assert "ip6 daddr" in command
assert "udp dport 4242" in command
assert " tcp " not in command
assert "|| true" not in command
assert "2001:db8" not in command

# Seeded negative 10 uses interface identifiers that are also nftables grammar
# tokens. The runtime rule must pass them as quoted string data inside one
# nftables statement, never as separate unquoted CLI tokens.
keyword_rule = copy.deepcopy(RULE)
keyword_rule["fromInterface"] = "policy"
keyword_rule["toInterface"] = "access"
keyword_commands = rules_for_cpm_rule(keyword_rule)
assert len(keyword_commands) == 1, keyword_commands
keyword_command = keyword_commands[0]

# The FS-370 completeness validator must recognize the shell-quoted runtime
# materializer form just as it recognizes a static `nft` command.  This is the
# exact policy-node shape emitted by the complete FS-230 five-node row.
runtime_policy_node = {"forwardingIntent": {"rules": [RULE]}}
validate_fs370_forwarding_commands(runtime_policy_node, {}, commands)
try:
    validate_fs370_forwarding_commands(runtime_policy_node, {}, [])
except ValueError as error:
    assert "missing-tenant-accept diagnostic" in str(error)
else:
    raise AssertionError("missing protected runtime accept was not rejected")

family_only = copy.deepcopy(RULE)
family_only.pop("destinationRuntimeAddresses")
family_only["destinationPrefixes"] = []
family_commands = rules_for_cpm_rule(family_only)
assert len(family_commands) == 1, family_commands
assert "udp dport 4242" in family_commands[0]

static = copy.deepcopy(family_only)
static["destinationPrefixes"] = [
    {"family": 6, "prefix": "2001:db8:230:2::4242/128"}
]
static_commands = rules_for_cpm_rule(static)
assert len(static_commands) == 1, static_commands
assert "ip6 daddr 2001:db8:230:2::4242/128" in static_commands[0]

for mutation in (
    lambda value: value["destinationRuntimeAddresses"][0].pop("sourceFile"),
    lambda value: value.update(destinationPrefixes=static["destinationPrefixes"]),
    lambda value: value["matches"][0].update(proto="icmpv6"),
    lambda value: value.update(translationMode="nat66"),
):
    invalid = copy.deepcopy(RULE)
    mutation(invalid)
    try:
        rules_for_cpm_rule(invalid)
    except ValueError as error:
        assert "FS-230-HDS-010-SDS-010-SMS-040" in str(error)
    else:
        raise AssertionError("invalid runtime destination was accepted")

runtime_route = {
    "family": 6,
    "sourceFile": SOURCE,
    "delegatedPrefixLength": 48,
    "perTenantPrefixLength": 64,
    "slot": 2,
    "via6": "fd00:1000::1",
    "intent": {
        "kind": "runtime-routed-prefix-return",
        "source": "intent-routed-prefix",
    },
}
retained = _dict_list([runtime_route], "interface.routes.ipv6")
assert retained == [runtime_route]
node_data = {
    "interfaces": {
        "toward-target": {
            "addr6": "fd00:1000::2/127",
            "routes": {"ipv4": [], "ipv6": retained},
            "policyRoutingAllocation": {"tableId": 1002},
        },
        "other-lane": {
            "routes": {"ipv4": [], "ipv6": []},
            "policyRoutingAllocation": {"tableId": 1005},
        },
    }
}
route_commands = _render_runtime_delegated_routes(
    node_data, {"toward-target": "eth1", "other-lane": "eth2"}
)
assert len(route_commands) == 1, route_commands
route_command = route_commands[0]
assert "clab-protected-ipv6-materializer" in route_command
assert 'ip -6 route replace "$runtime_prefix"' in route_command
assert 'ip -6 route replace table 1002 "$runtime_prefix"' in route_command
assert 'ip -6 route replace table 1005 "$runtime_prefix"' in route_command
assert "2001:db8" not in route_command

node = NodeModel(
    name="core",
    role="core",
    routing_domain="lab",
    routing_mode="static",
    interfaces={
        "toward-target": InterfaceModel(
            name="toward-target",
            routes={"ipv4": [], "ipv6": [runtime_route]},
        )
    },
    forwarding_intent={"rules": [RULE]},
)
assert _protected_runtime_binds(node) == [f"{SOURCE}:{SOURCE}:ro"]

with tempfile.TemporaryDirectory() as raw_tmp:
    tmp = Path(raw_tmp)
    log = tmp / "commands.log"
    materializer = tmp / "clab-protected-ipv6-materializer"
    materializer.write_text(
        "#!/bin/sh\n"
        "case \" $* \" in\n"
        "  *' --interface-identifier '*) printf '%s\\n' '2001:db8:230:2::4242/128' ;;\n"
        "  *) printf '%s\\n' '2001:db8:230:2::/64' ;;\n"
        "esac\n"
    )
    materializer.chmod(0o755)
    nft = tmp / "nft"
    nft.write_text(
        "#!/bin/sh\n"
        "test \"$#\" -eq 1 || { printf '%s\\n' "
        "'diagnostic.clab-nft-interface-literal-invalid: nft statement was split into raw tokens' >&2; exit 1; }\n"
        "case \"$1\" in\n"
        "  *'iifname \"policy\"'*'oifname \"access\"'*) ;;\n"
        "  *) printf '%s\\n' "
        "'diagnostic.clab-nft-interface-literal-invalid: keyword-like interface was not serialized as string data' >&2; exit 1 ;;\n"
        "esac\n"
        "printf '%s\\n' \"$1\" >>\"$NFT_STATEMENT_LOG\"\n"
    )
    nft.chmod(0o755)
    ip = tmp / "ip"
    ip.write_text("#!/bin/sh\nprintf 'ip %s\\n' \"$*\" >>\"$COMMAND_LOG\"\n")
    ip.chmod(0o755)
    env = dict(os.environ)
    env["PATH"] = f"{tmp}:/usr/bin:/bin"
    env["COMMAND_LOG"] = str(log)
    nft_statement_log = Path(os.environ["TEST_TMP_DIR"]) / "runtime-nft-statements"
    env["NFT_STATEMENT_LOG"] = str(nft_statement_log)
    subprocess.run(keyword_command, shell=True, check=True, env=env)
    subprocess.run(route_command, shell=True, check=True, env=env)
    rendered_nft = nft_statement_log.read_text()
    rendered = log.read_text()
    assert 'iifname "policy" oifname "access"' in rendered_nft
    assert "ip6 daddr 2001:db8:230:2::4242/128" in rendered_nft
    assert "udp dport 4242 counter accept" in rendered_nft
    assert "route replace 2001:db8:230:2::/64" in rendered
    assert "route replace table 1002 2001:db8:230:2::/64" in rendered
    assert "route replace table 1005 2001:db8:230:2::/64" in rendered

print("PASS FS-230-HDS-010-SDS-010-SMS-040 CLAB protected IPv6 ingress contract")
PY

{
  printf '%s\n' 'add table inet fw'
  printf '%s\n' 'add chain inet fw forward { type filter hook forward priority filter; policy drop; }'
  cat "${tmp_dir}/runtime-nft-statements"
} >"${tmp_dir}/runtime-nft-batch.nft"

# nft is the authority on the rendered batch; the namespace it runs in is a
# property of the host, so the helper picks one (unprivileged userns, else root
# netns). See tests/lib/nft-netns-check.sh.
nix shell --no-write-lock-file --inputs-from "${repo_root}" nixpkgs#nftables nixpkgs#util-linux --command \
  bash "${repo_root}/tests/lib/nft-netns-check.sh" "${tmp_dir}/runtime-nft-batch.nft"

helper="${repo_root}/docker-clab-frr-plus-tooling/protected-ipv6-materializer.py"

REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
    system = builtins.currentSystem;
    traceId = "FS-230-HDS-010-SDS-010-SMS-040";
    row = flake.inputs.network-labs.outPath + "/GAMP/SMT/${traceId}";
    cpm = flake.inputs.network-control-plane-model.lib.${system}.compileAndBuild {
      input = import (row + "/intent.nix");
      inventory = import (row + "/inventory-clab.nix");
    };
  in
  { inherit (cpm) control_plane_model; }
' >"${tmp_dir}/cpm.json"

REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
    row = flake.inputs.network-labs.outPath + "/GAMP/SMT/FS-230-HDS-010-SDS-010-SMS-040";
  in
  import (row + "/inventory-clab.nix")
' >"${tmp_dir}/renderer-inventory.json"

emit_canonical_bundle "${tmp_dir}/cpm.json" "${tmp_dir}/bundle.json" "clab-fs230"

CLABGEN_RENDERER_INVENTORY_JSON="${tmp_dir}/renderer-inventory.json" \
  nix run --no-write-lock-file "path:${repo_root}#generate-clab-config" -- \
    "${tmp_dir}/bundle.json" \
    "${tmp_dir}/fabric.clab.yml" \
    "${tmp_dir}/bridges.nix"

nix shell --no-write-lock-file --inputs-from "${repo_root}" nixpkgs#yq-go --command \
  yq -o=json '.' "${tmp_dir}/fabric.clab.yml" >"${tmp_dir}/fabric.clab.json"

"${repo_root}/tests/validate-topology-conformance.sh" \
  "${tmp_dir}/bundle.json" \
  "${tmp_dir}/renderer-inventory.json" \
  "${tmp_dir}/fabric.clab.yml"

TOPOLOGY="${tmp_dir}/fabric.clab.json" PYTHONDONTWRITEBYTECODE=1 \
  PYTHONPYCACHEPREFIX="${TMPDIR:-/var/tmp}/pycache" python3 - <<'PY'
import json
import os
from pathlib import Path

trace_id = "FS-230-HDS-010-SDS-010-SMS-040"
relation_id = f"{trace_id}__lab-wan-to-nebula-ipv6"
source_file = "/run/secrets/fs230-lab-dmz-ipv6-prefix"

with Path(os.environ["TOPOLOGY"]).open(encoding="utf-8") as handle:
    topology = json.load(handle)["topology"]

linux_nodes = {
    name: node
    for name, node in topology["nodes"].items()
    if node.get("kind") == "linux" and trace_id in name
}
expected_suffixes = {
    "access-dmz",
    "core-lab-wan",
    "downstream-selector",
    "policy",
    "upstream-selector",
}
if {name.rsplit(f"{trace_id}-", 1)[-1] for name in linux_nodes} != expected_suffixes:
    raise AssertionError("complete five-node FS-230 CLAB chain was not rendered")

all_commands: list[str] = []
for name, node in linux_nodes.items():
    binds = node.get("binds", [])
    expected_bind = f"{source_file}:{source_file}:ro"
    if binds != [expected_bind]:
        raise AssertionError(f"{name}: protected source is not mounted exactly once read-only")
    if "clab.access-advertisements.runtime" in node.get("labels", {}):
        raise AssertionError(f"{name}: routed-prefix bind was classified as Kea runtime")
    commands = node.get("exec", [])
    all_commands.extend(commands)
    relation_commands = [command for command in commands if relation_id in command]
    if len(relation_commands) != 1:
        raise AssertionError(f"{name}: expected one relation-owned runtime accept")
    command = relation_commands[0]
    required = (
        "clab-protected-ipv6-materializer",
        f"--source {source_file}",
        "--delegated-prefix-length 48",
        "--tenant-prefix-length 64",
        "--slot 35",
        "--interface-identifier 0:0:0:0:0:0:0:4242",
        "meta nfproto ipv6",
        "meta l4proto udp",
        "udp dport 4242",
        "counter accept",
    )
    if not all(fragment in command for fragment in required):
        raise AssertionError(f"{name}: protected UDP/4242 materializer is incomplete")
    if "tcp dport 4242" in command or "tcp dport { 4242 }" in command:
        raise AssertionError(f"{name}: unintended TCP/4242 authority")

joined = "\n".join(all_commands)
for forbidden in (
    " masquerade",
    " snat ",
    " dnat ",
    "runtime-origin-egress",
    'iifname "upstream" oifname "wan0" counter accept',
):
    if forbidden in joined:
        raise AssertionError(f"unintended egress/translation authority: {forbidden}")
PY

source_file="${tmp_dir}/prefix"
printf '%s\n' '2001:db8:230::/48' >"${source_file}"
derived_prefix="$(${helper} \
    --source "${source_file}" \
    --delegated-prefix-length 48 \
    --tenant-prefix-length 64 \
    --slot 2)"
test "${derived_prefix}" = '2001:db8:230:2::/64'
derived="$(${helper} \
    --source "${source_file}" \
    --delegated-prefix-length 48 \
    --tenant-prefix-length 64 \
    --slot 2 \
    --interface-identifier '::4242')"
test "${derived}" = '2001:db8:230:2::4242/128'

printf '%s\n' '2001:db8:230::/56' >"${source_file}"
if "${helper}" \
    --source "${source_file}" \
    --delegated-prefix-length 48 \
    --tenant-prefix-length 64 \
    --slot 2 \
    --interface-identifier '::4242' >"${tmp_dir}/stdout" 2>"${tmp_dir}/stderr"; then
    echo "invalid protected prefix accepted" >&2
    exit 1
fi
test ! -s "${tmp_dir}/stdout"
if grep -q '2001:db8' "${tmp_dir}/stderr"; then
    echo "protected prefix leaked in diagnostic" >&2
    exit 1
fi

printf 'PASS FS-230-HDS-010-SDS-010-SMS-040 protected Nebula IPv6 ingress CLAB rendering\n'
