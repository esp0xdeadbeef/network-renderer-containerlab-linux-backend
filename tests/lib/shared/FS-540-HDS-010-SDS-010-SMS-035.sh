#!/usr/bin/env bash
# GAMP-ID: FS-540-HDS-010-SDS-010-SMS-035
# GAMP-SCOPE: software-module-test
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --json --impure --expr '
let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  system = builtins.currentSystem;
  labs = flake.inputs.network-labs.outPath;
  traceId = "FS-540-HDS-010-SDS-010-SMS-030";
  source = import (labs + "/GAMP/SMT/FS-540-HDS-010-SDS-010-SMS-030/intent.nix");
  inventory = import (labs + "/GAMP/SMT/FS-540-HDS-010-SDS-010-SMS-030/inventory-clab.nix");
  built = flake.inputs.network-control-plane-model.libBySystem.${system}.compileAndBuild {
    input = source;
    inherit inventory;
  };
in
built.control_plane_model
' >"${tmp_dir}/cpm.json"

unbound_out="$(nix build --no-write-lock-file --inputs-from "${repo_root}" --no-link --print-out-paths "nixpkgs#unbound^out")"
dns_root_out="$(nix build --no-write-lock-file --inputs-from "${repo_root}" --no-link --print-out-paths "nixpkgs#dns-root-data^out")"

CPM_JSON="${tmp_dir}/cpm.json" \
UNBOUND_CHECKCONF="${unbound_out}/bin/unbound-checkconf" \
UNBOUND_ROOT_KEY="${dns_root_out}/root.key" \
REPO_ROOT="${repo_root}" \
PYTHONPATH="${repo_root}" \
python3 - <<'PY'
from __future__ import annotations

import copy
from ipaddress import ip_address, ip_interface, ip_network
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

from clabgen.s88.CM.dns_service import render_dns_service
from clabgen.s88.CM.linux_wan_dynamic import render as render_dynamic_wan
from clabgen.cpm_solver import control_plane_model_to_solver_json
from clabgen.s88.site.model_builder import build_nodes, tenant_prefix_owners
from clabgen.s88.site.node_runtime import build_node_data, render_linux_node


with open(os.environ["CPM_JSON"], encoding="utf-8") as handle:
    cpm = json.load(handle)

from clabgen.canonical_bundle import control_plane_envelope  # noqa: E402
from clabgen.testing.canonical_fixture import canonical_bundle_path  # noqa: E402

# FS-310-HDS-040-SDS-010-SMS-100/-102: the solver takes CANONICAL collections
# from one released bundle. It used to take the producer envelope, and the two
# call sites below still passed {"control_plane_model": ...} -- which is the plain
# artifact, not a bundle. After the boundary was enforced they raised
# "canonical.canonicalSites must be an object", and that was the evidence the
# refactor had reached the renderer without reaching its tests.
#
# The fixture CPM is released by network-realization-model itself (never a
# fabricated stamp): tests/lib/canonical-bundle.sh -> emit_canonical_bundle.
_bundle_path = canonical_bundle_path(
    Path(os.environ.get("REPO_ROOT", os.environ.get("SMS_TEST_REPO_ROOT", "."))).resolve(),
    cpm,
    "fs540-clab",
)
with open(_bundle_path, encoding="utf-8") as _handle:
    _bundle = json.load(_handle)
solver = control_plane_model_to_solver_json(control_plane_envelope(_bundle))
sites = [
    site
    for enterprise in solver["enterprise"].values()
    for site in enterprise["site"].values()
]
assert len(sites) == 1
site = sites[0]
models = build_nodes(site, tenant_prefix_owners(site))
targets = {}
eth_maps = {}
for name, model in models.items():
    eth_map = {
        ifname: (iface.runtime_if_name or f"eth{index}")
        for index, (ifname, iface) in enumerate(model.interfaces.items(), 1)
    }
    eth_maps[name] = eth_map
    targets[name] = build_node_data(name, model, eth_map)


def target_for(logical_name):
    return targets[logical_name]


def rendered_script(target):
    commands = render_dns_service(target, target["name"])
    assert len(commands) == 1
    argv = shlex.split(commands[0])
    assert argv[:2] == ["sh", "-c"]
    return argv[2]


def unbound_config(script):
    match = re.search(
        r"cat >/tmp/clabgen-unbound[.]conf <<'UNBOUND'\n(.*?)\nUNBOUND\n",
        script,
        re.DOTALL,
    )
    assert match is not None
    return match.group(1)


def unbound_reconcile_script(script):
    match = re.search(
        r"cat >/tmp/clabgen-reconcile-unbound[.]sh <<'RECONCILE_UNBOUND'\n(.*?)\nRECONCILE_UNBOUND\n",
        script,
        re.DOTALL,
    )
    assert match is not None
    return match.group(1)


recursive = target_for("access-recursive")
local = target_for("access-local")
core = target_for("core-primary")

recursive_script = rendered_script(recursive)
local_script = rendered_script(local)
core_script = rendered_script(core)
core_dynamic_commands = render_dynamic_wan(core, eth_maps["core-primary"])
core_dynamic_payloads = [shlex.split(command)[2] for command in core_dynamic_commands]
core_dynamic_script = "\n".join(core_dynamic_payloads)
recursive_config = unbound_config(recursive_script)
local_config = unbound_config(local_script)
core_config = unbound_config(core_script)
core_reconcile_script = unbound_reconcile_script(core_script)


def check_config(config):
    rendered = config.replace(
        "/tmp/clabgen-unbound-root.key", os.environ["UNBOUND_ROOT_KEY"]
    ).replace('username: "unbound"', 'username: ""')
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8") as handle:
        handle.write(rendered)
        handle.flush()
        result = subprocess.run(
            [os.environ["UNBOUND_CHECKCONF"], handle.name],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    assert result.returncode == 0


for config in (recursive_config, local_config, core_config):
    check_config(config)

assert "clabgen-dns-proxy.py" not in recursive_script + local_script + core_script
assert "unbound-checkconf /tmp/clabgen-unbound.conf" in recursive_script
assert "nohup unbound -d -c /tmp/clabgen-unbound.conf" in core_script
assert 'username: "unbound"' in core_config
assert 'username: ""' not in core_config
assert "DNS listener endpoints did not become available" in core_script
assert "tentative|dadfailed" in core_script
assert "DNS resolver did not remain available" in core_script
assert core_reconcile_script.count("for attempt in $(seq 1 3000)") == 1
assert core_reconcile_script.count("for attempt in $(seq 1 600)") == 1
assert '$4 == address || index($4, address "/") == 1' in core_reconcile_script
assert "for attempt in $(seq 1 100)" not in core_script
assert core_script.rstrip().endswith("chmod 0700 /tmp/clabgen-reconcile-unbound.sh")

recursive_dns = recursive["services"]["dns"]
core_dns = core["services"]["dns"]
named_core = next(
    resolver
    for resolver in recursive_dns["upstreamResolvers"]
    if resolver.get("kind") == "named-core-resolver"
)
core_endpoint_binding = core_dns["serviceEndpointBindings"][0]
assert named_core["endpointAuthority"]["relationId"] == core_endpoint_binding["relationId"]
assert (
    named_core["endpointAuthority"]["terminalAttachmentId"]
    == core_endpoint_binding["terminalAttachmentId"]
)
assert core_endpoint_binding["addresses"] == core_dns["listen"]
terminal_interfaces = [
    interface
    for interface in core["interfaces"].values()
    if interface.get("backingRef", {}).get("id")
    == core_endpoint_binding["terminalAttachmentId"]
]
assert len(terminal_interfaces) == 1
terminal_ifname = terminal_interfaces[0]["runtimeIfName"]
terminal_addresses = {
    ip_interface(terminal_interfaces[0][key]).ip
    for key in ("addr4", "addr6")
    if terminal_interfaces[0].get(key)
}
# FS-525 D1 binds the answering identity to the node and makes it invariant
# across the access relations it serves; D6 lets an ownership-loopback address
# satisfy D1 when the model assigns it as the service identity. D2 is explicit
# that a per-relation or point-to-point attachment endpoint is path provenance
# and shall not become the listener or forwarder address. This fixture's
# resolver service identity is its loopback, so the binding carries that
# node-stable identity -- never the terminal attachment transport address.
loopback = core["loopback"]
loopback_addresses = {
    ip_interface(loopback[key]).ip
    for key in ("ipv4", "ipv6")
    if loopback.get(key)
}
binding_addresses = {
    ip_address(address) for address in core_endpoint_binding["addresses"]
}
assert binding_addresses == loopback_addresses, (
    "service endpoint binding must carry the node-stable resolver service "
    f"identity, got {sorted(str(a) for a in binding_addresses)}"
)
assert binding_addresses != terminal_addresses, (
    "FS-525 D2: the per-relation terminal attachment endpoint must not become "
    "the resolver listener address"
)
assert {ip_address(address) for address in named_core["addresses"]} == binding_addresses, (
    "requester forwarder must match the provider listener per family"
)
for address in core_endpoint_binding["addresses"]:
    parsed = ip_address(address)
    prefix = 128 if parsed.version == 6 else 32
    family = "ip -6" if parsed.version == 6 else "ip"
    fragment = f"{family} addr replace {parsed}/{prefix} dev {terminal_ifname}"
    # The service identity is modeled on the node, and the container runtime
    # does not preconfigure node loopbacks on `lo`; the resolver therefore
    # materializes D1 on the modeled terminal attachment so it is reachable
    # through the requester lane. The transport endpoint itself is not D1.
    assert fragment in core_script
for address in terminal_addresses:
    parsed = ip_address(address)
    prefix = 128 if parsed.version == 6 else 32
    family = "ip -6" if parsed.version == 6 else "ip"
    fragment = f"{family} addr replace {parsed}/{prefix} dev {terminal_ifname}"
    assert fragment not in core_script

distinct_endpoint = copy.deepcopy(core)
distinct_addresses = [
    str(ip_address(int(ip_address(address)) + 1024))
    for address in core_endpoint_binding["addresses"]
]
distinct_endpoint["services"]["dns"]["listen"] = distinct_addresses
distinct_endpoint["services"]["dns"]["serviceEndpointBindings"][0][
    "addresses"
] = distinct_addresses
distinct_script = rendered_script(distinct_endpoint)
for address in distinct_addresses:
    parsed = ip_address(address)
    prefix = 128 if parsed.version == 6 else 32
    family = "ip -6" if parsed.version == 6 else "ip"
    fragment = f"{family} addr replace {parsed}/{prefix} dev {terminal_ifname}"
    assert fragment in distinct_script
    assert distinct_script.index(fragment) < distinct_script.index(
        "nohup unbound -d -c /tmp/clabgen-unbound.conf"
    )
assert 'forward-zone:\n  name: "."' in recursive_config
for address in named_core["addresses"]:
    assert f'forward-addr: "{ip_address(address)}"' in recursive_config
for policy in recursive_dns["requesterPolicies"]:
    # FS-540-SDS-035: a forwarding-capable requester of a shared namespace is
    # authorized with `allow`; `refuse_non_local` is for a local-data-only
    # source. Render whichever action the canonical record emits.
    assert policy["action"] in {"allow", "refuse_non_local"}
    for prefix in policy["sourcePrefixes"]:
        assert (
            f'access-control: "{ip_network(prefix, strict=False)}" {policy["action"]}'
            in recursive_config
        )
assert "allow" in {policy["action"] for policy in recursive_dns["requesterPolicies"]}

local_dns = local["services"]["dns"]
assert 'local-zone: "." refuse' in local_config
assert 'local-zone: "." static' not in local_config
assert 'forward-zone:\n  name: "."' not in local_config
for prefix in local_dns["allowFrom"]:
    rendered_prefix = ip_network(prefix, strict=False)
    assert f'access-control: "{rendered_prefix}" allow' in local_config
    assert f'access-control: "{rendered_prefix}" refuse_non_local' not in local_config
assert 'access-control: "127.0.0.0/8" allow' in local_config
assert 'access-control: "::1/128" allow' in local_config
for zone in local_dns["localForwardZones"]:
    assert f'forward-zone:\n  name: "{zone["name"]}"' in local_config
    assert "forward-first: no" in local_config
    for address in zone["forwardTo"]:
        assert f'forward-addr: "{ip_address(address)}"' in local_config
for policy in local_dns["requesterPolicies"]:
    assert policy["action"] == "refuse_non_local"
    for prefix in policy["sourcePrefixes"]:
        assert f'access-control: "{ip_network(prefix, strict=False)}" refuse_non_local' in local_config
assert 'local-zone: "lab." transparent' in local_config
assert 'local-zone: "lab." static' not in local_config

assert "forward-zone:" not in core_config
assert 'auto-trust-anchor-file: "/tmp/clabgen-unbound-root.key"' in core_config
assert "install -o unbound -g unbound -m 0600 /usr/share/dns/root.key" in core_script

core_origin = core["runtimeOriginEgress"]
core_policy = core_origin["policyRouting"]
assert core_origin["policyRoutingRequired"] is True
assert core_origin["uplinks"] == [core_policy["selectedUplink"]]
assert core_policy["source"] == "control-plane-model"
mark = core_policy["firewallMark"]
priority = core_policy["rulePriority"]
table = core_policy["tableId"]
for fragment in (
    "nft add table inet s88_dns_egress",
    "type route hook output priority mangle; policy accept;",
    f"udp dport 53 meta mark set {mark}",
    f"tcp dport 53 meta mark set {mark}",
    f"ip rule add fwmark {mark} priority {priority} table {table}",
    f"ip -6 rule add fwmark {mark} priority {priority} table {table}",
    'dns_service_uid="$(id -u unbound)"',
    f'ip rule add uidrange "${{dns_service_uid}}-${{dns_service_uid}}" ipproto udp dport 53 priority {priority} table {table}',
    f'ip rule add uidrange "${{dns_service_uid}}-${{dns_service_uid}}" ipproto tcp dport 53 priority {priority} table {table}',
    f'ip -6 rule add uidrange "${{dns_service_uid}}-${{dns_service_uid}}" ipproto udp dport 53 priority {priority} table {table}',
    f'ip -6 rule add uidrange "${{dns_service_uid}}-${{dns_service_uid}}" ipproto tcp dport 53 priority {priority} table {table}',
):
    assert fragment in core_script
process_wide_uid_rule = re.compile(
    rf'ip (?:-6 )?rule add uidrange "\$\{{dns_service_uid\}}-\$\{{dns_service_uid\}}" priority {priority} table {table}'
)
assert process_wide_uid_rule.search(core_script) is None
assert core_script.index("nft add table inet s88_dns_egress") < core_script.index(
    "cat >/tmp/clabgen-reconcile-unbound.sh"
)
# The lane interface and policy table are canonical realization facts emitted by
# the control plane; assert the dynamic-WAN hooks against that emitted authority
# rather than a snapshot table number.
selected_ifname = core_policy["runtimeIfName"]
for fragment in (
    f"/run/udhcpc.{selected_ifname}.s88-table-{table}",
    f'ip -4 route replace table {table} default via "$router" dev "$interface"',
    f"/run/s88-ra-route-{selected_ifname}-table-{table}.sh",
    f"route=\"$(ip -6 route show table main default dev {selected_ifname} | sed -n '1s/^default //; s/ expires [^ ]*//; p')\"",
    f"selected_route=\"$(ip -6 route show table {table} default dev {selected_ifname} | sed -n '1s/ expires [^ ]*//; p')\"",
    'if [ "default $route" != "$selected_route" ]; then',
    f"ip -6 route replace table {table} default $route dev {selected_ifname}",
    f"ip -6 monitor route dev {selected_ifname}",
):
    assert fragment in core_dynamic_script, (fragment, core_dynamic_script)
assert "${route#" not in core_dynamic_script
ra_route_sample = subprocess.run(
    ["sed", "-n", "1s/^default //; s/ expires [^ ]*//; p"],
    input="default via fe80::1 proto ra metric 1024 expires 75sec pref medium\n",
    text=True,
    capture_output=True,
    check=True,
).stdout.strip()
assert ra_route_sample == "via fe80::1 proto ra metric 1024 pref medium"
assert f"dev {selected_ifname}" in core_dynamic_script
for command, payload in zip(core_dynamic_commands, core_dynamic_payloads, strict=True):
    argv = shlex.split(command)
    assert argv[:2] == ["sh", "-c"]
    assert subprocess.run(["sh", "-n", "-c", payload], check=False).returncode == 0


def rejected(target, code):
    try:
        rendered_script(target)
    except ValueError as error:
        diagnostic = str(error)
        assert code in diagnostic
        assert not re.search(r"(?:[0-9]{1,3}\.){3}[0-9]{1,3}", diagnostic)
        assert not re.search(r"(?:[0-9A-Fa-f]{0,4}:){2,}", diagnostic)
        return
    raise AssertionError(f"seeded negative did not raise {code}")


leaking = copy.deepcopy(local)
leaking["services"]["dns"]["localOnlyPolicy"]["recursion"] = True
rejected(leaking, "DNS_LOCAL_ONLY_AUTHORITY_LEAK")

recursive_local_allow = copy.deepcopy(local)
for policy in recursive_local_allow["services"]["dns"]["requesterPolicies"]:
    policy["action"] = "allow"
rejected(recursive_local_allow, "DNS_LOCAL_ONLY_AUTHORITY_LEAK")

divergent = copy.deepcopy(recursive)
divergent["services"]["dns"]["forwarders"] = ["seeded-mismatch"]
rejected(divergent, "DNS_RENDERER_CONTRACT_DIVERGENCE")

missing_endpoint_authority = copy.deepcopy(recursive)
next(
    resolver
    for resolver in missing_endpoint_authority["services"]["dns"]["upstreamResolvers"]
    if resolver.get("kind") == "named-core-resolver"
).pop("endpointAuthority")
rejected(missing_endpoint_authority, "DNS_RENDERER_CONTRACT_DIVERGENCE")

divergent_core_endpoint = copy.deepcopy(core)
divergent_core_endpoint["services"]["dns"]["serviceEndpointBindings"][0]["addresses"] = [
    "seeded.v4",
    "seeded:v6",
]
rejected(divergent_core_endpoint, "DNS_RENDERER_CONTRACT_DIVERGENCE")

unbound_core_endpoint = copy.deepcopy(core)
unbound_core_endpoint["services"]["dns"]["serviceEndpointBindings"][0][
    "terminalAttachmentId"
] = "link::seeded-missing-terminal"
rejected(unbound_core_endpoint, "DNS_RENDERER_CONTRACT_DIVERGENCE")

missing_egress_policy = copy.deepcopy(core)
missing_egress_policy["runtimeOriginEgress"].pop("policyRouting")
rejected(missing_egress_policy, "DNS_RENDERER_CONTRACT_DIVERGENCE")

divergent_egress_allocation = copy.deepcopy(core)
selected_name = divergent_egress_allocation["runtimeOriginEgress"]["policyRouting"][
    "selectedInterface"
]
divergent_egress_allocation["interfaces"][selected_name][
    "policyRoutingAllocation"
]["tableId"] += 1
rejected(divergent_egress_allocation, "DNS_RENDERER_CONTRACT_DIVERGENCE")

shadowed_namespace = copy.deepcopy(local)
next(
    zone
    for zone in shadowed_namespace["services"]["dns"]["localZones"]
    if zone.get("name") == "lab."
)["type"] = "static"
rejected(shadowed_namespace, "DNS_LOCAL_NAMESPACE_SHADOWED")

fatal = copy.deepcopy(recursive)
fatal["services"]["dns"]["reproducibilityWarnings"] = [
    {"code": "DNS_EGRESS_SELECTION_AMBIGUOUS", "disposition": "fail-closed"}
]
rejected(fatal, "DNS_EGRESS_SELECTION_AMBIGUOUS")

warned = copy.deepcopy(recursive)
warned["services"]["dns"]["reproducibilityWarnings"] = [
    {"code": "DNS_CORE_UPSTREAM_HARDCODED", "disposition": "warn"}
]
warning_script = rendered_script(warned)
assert "DNS_CORE_UPSTREAM_HARDCODED" in warning_script
assert "address material is intentionally omitted" in warning_script

for name in ("access-recursive", "access-local", "core-primary"):
    rendered_node = render_linux_node(name, models[name], eth_maps[name])
    assert rendered_node["labels"]["clab.dns.runtime"] == "unbound"
policy_node = render_linux_node("policy", models["policy"], eth_maps["policy"])
assert "clab.dns.runtime" not in policy_node["labels"]

repo_root = Path(os.environ["REPO_ROOT"])
host_module = (repo_root / "host-module.nix").read_text(encoding="utf-8")
deploy_clab = (repo_root / "deploy-clab.sh").read_text(encoding="utf-8")
for content in (host_module, deploy_clab):
    assert "label=clab.dns.runtime=unbound" in content
    assert "/tmp/clabgen-reconcile-unbound.sh" in content
assert "reconcile-dns-services.sh" in host_module
deploy_pos = host_module.index("bash '$work_dir/deploy-containerlab-on-host.sh'")
post_bridge_pos = host_module.index("bash '$work_dir/setup-bridge-links.sh'", deploy_pos)
dns_reconcile_pos = host_module.index("bash '$work_dir/reconcile-dns-services.sh'", deploy_pos)
verify_pos = host_module.index("bash '$work_dir/verify-containerlab-deploy.sh'", deploy_pos)
assert deploy_pos < post_bridge_pos < dns_reconcile_pos < verify_pos
assert "reconcile_dns_services \"${name}\"" in deploy_clab
assert deploy_clab.index('reconcile_dns_services "${name}"') < deploy_clab.index(
    'verify_fabric_containers "${name}"'
)

print("PASS FS-540 CLAB reproducible DNS authority materialization")
PY
