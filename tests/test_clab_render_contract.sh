#!/usr/bin/env bash
# FS IDs: FS-110 FS-150 FS-161 FS-168 FS-169 FS-230 FS-310 FS-315 FS-320 FS-321 FS-770 FS-780 FS-860 FS-870 FS-970
#
# Construction-only renderer evidence: renders one real canonical realization
# bundle through generate-clab-config and asserts the generated Containerlab
# topology, per-node runtime exec, firewall/route/interface mapping, selector
# audit sidecar and host bridge plan. It does not start Containerlab or prove
# live packet/lab behavior; live behavior requires a lab-host/FAT run.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"
tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/clab-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

example="${network_labs_root}/examples/single-wan-uplink-static-egress"
bundle="${tmp}/bundle.json"
build_example_bundle "$example" "$bundle" "lab-host"

contract_python="$(nix build --extra-experimental-features 'nix-command flakes' --no-write-lock-file --no-link --print-out-paths "path:${repo_root}#clab-test-python")/bin/python"

run_clab_with() {
  local input="$1" topo="$2" bridges="$3"
  ( cd "$repo_root" && nix run --extra-experimental-features 'nix-command flakes' --no-write-lock-file "path:${repo_root}#generate-clab-config" -- "$input" "$topo" "$bridges" )
}

run_clab() {
  local topo="$1" bridges="$2"
  run_clab_with "$bundle" "$topo" "$bridges"
}

mkdir -p "${tmp}/run-a" "${tmp}/run-b"
run_clab "${tmp}/run-a/fabric.yml" "${tmp}/run-a/bridges.nix" >"${tmp}/run-a/log" 2>"${tmp}/run-a/err"
run_clab "${tmp}/run-b/fabric.yml" "${tmp}/run-b/bridges.nix" >"${tmp}/run-b/log" 2>"${tmp}/run-b/err"

"${contract_python}" - \
  "$bundle" \
  "${tmp}/run-a/fabric.yml" \
  "${tmp}/run-b/fabric.yml" \
  "${tmp}/run-a/bridges.nix" \
  "${tmp}/run-b/bridges.nix" \
  "${tmp}/run-a/fabric.selector-interface-relation-audit.json" \
  "${tmp}/run-b/fabric.selector-interface-relation-audit.json" <<'PY'
import hashlib
import ipaddress
import json
import re
import sys
from pathlib import Path

import yaml

(
    bundle_path,
    topo_a_path,
    topo_b_path,
    bridges_a_path,
    bridges_b_path,
    sidecar_a_path,
    sidecar_b_path,
) = [Path(p) for p in sys.argv[1:8]]

topo_a = topo_a_path.read_text()
topo_b = topo_b_path.read_text()
bridges_a = bridges_a_path.read_text()
bridges_b = bridges_b_path.read_text()
sidecar_a_path_text = sidecar_a_path.read_text()
sidecar_b_text = sidecar_b_path.read_text()


def topology_part(text: str) -> str:
    marker = "# fabric.clab.yml\n"
    idx = text.find(marker)
    return text[idx:] if idx >= 0 else text


assert topology_part(topo_a) == topology_part(topo_b), "CLAB topology is not deterministic"
assert bridges_a == bridges_b, "CLAB bridge plan is not deterministic"
assert sidecar_a_path_text == sidecar_b_text, (
    "CLAB selector-interface relation audit is not deterministic"
)


def parse_bridges(text: str):
    bridge_match = re.search(r"(?ms)^\s*bridges\s*=\s*\[\n(.*?)^\s*\];", text)
    assert bridge_match, "bridge artifact lacks bridges list"
    bridges = re.findall(r'"([^"]+)"', bridge_match.group(1))

    networks_match = re.search(
        r"(?ms)^\s*bridgeNetworks\s*=\s*builtins\.fromJSON\s*''\n(.*?)^\s*'';",
        text,
    )
    assert networks_match, "bridge artifact lacks bridgeNetworks JSON"
    bridge_networks = json.loads(networks_match.group(1))
    assert isinstance(bridge_networks, dict), "bridgeNetworks must be an object"

    artifacts_match = re.search(
        r"(?ms)^\s*labEmulationArtifacts\s*=\s*builtins\.fromJSON\s*''\n(.*?)^\s*'';",
        text,
    )
    assert artifacts_match, "bridge artifact lacks labEmulationArtifacts JSON"
    lab_artifacts = json.loads(artifacts_match.group(1))
    assert isinstance(lab_artifacts, list), "labEmulationArtifacts must be a list"
    return bridges, bridge_networks, lab_artifacts


bridges_list, bridge_networks, _ = parse_bridges(bridges_a)
topology = yaml.safe_load(topo_a)
bundle = json.loads(bundle_path.read_text())
sidecar = json.loads(sidecar_a_path_text)

runtime_targets = {
    target["target"]: target
    for target in bundle["canonical"]["canonicalRuntimeTargets"]["targets"]
}
assert len(runtime_targets) == 7, (
    f"fixture must carry 7 canonical runtime targets, got {len(runtime_targets)}"
)

all_nodes = topology["topology"]["nodes"]
linux_nodes = {
    name: node for name, node in all_nodes.items() if node.get("kind") == "linux"
}
assert set(linux_nodes) == set(runtime_targets), (
    f"rendered router containers do not match canonical runtime targets: "
    f"missing={sorted(set(runtime_targets) - set(linux_nodes))} "
    f"invented={sorted(set(linux_nodes) - set(runtime_targets))}"
)
assert len(linux_nodes) == 7, (
    f"expected 7 rendered router containers, got {sorted(linux_nodes)}"
)

# Each rendered node's interface map/audit and bundled exec sequence must come
# from that target's canonical runtime interfaces.
for target, node in linux_nodes.items():
    labels = node.get("labels") or {}
    expected_map = {
        logical: iface["renderedIfName"]
        for logical, iface in runtime_targets[target]["interfaces"].items()
    }
    got_map = json.loads(labels.get("clab.interface.map", "{}"))
    assert got_map == expected_map, (
        f"{target}: clab.interface.map diverges from canonical runtime interfaces: "
        f"expected={expected_map} got={got_map}"
    )
    expected_audit = {runtime: logical for logical, runtime in expected_map.items()}
    got_audit = json.loads(labels.get("clab.interface.audit", "{}"))
    assert got_audit == expected_audit, (
        f"{target}: clab.interface.audit is not the inverse runtime/interface map"
    )

    exec_bundles = node.get("exec")
    assert isinstance(exec_bundles, list) and exec_bundles, (
        f"{target}: no exec materialization"
    )
    count = int(labels["clab.exec.command.count"])
    size = int(labels["clab.exec.bundle.size"])
    bundle_count = int(labels["clab.exec.bundle.count"])
    assert count > 0 and size > 0, f"{target}: invalid exec command/bundle size"
    assert bundle_count == len(exec_bundles) == (count + size - 1) // size, (
        f"{target}: exec bundle count {bundle_count} / list {len(exec_bundles)} "
        f"does not match {count} commands at bundle size {size}"
    )
    for index, command in enumerate(exec_bundles, 1):
        first = (index - 1) * size + 1
        last = min(index * size, count)
        assert command.startswith("sh -e -c "), (
            f"{target}: exec bundle {index} is not a shell bundle"
        )
        assert f"[clab-node-init] commands {first}-{last}/{count}" in command, (
            f"{target}: exec bundle {index} lacks its command range marker"
        )
        assert (
            f"touch /tmp/clabgen-exec-bundle-${{clab_bundle_generation}}-{index}.ready"
            in command
        ), f"{target}: exec bundle {index} lacks its completion marker"
        if index > 1:
            assert "clab_predecessor_ready" in command, (
                f"{target}: exec bundle {index} does not wait for the previous bundle"
            )

# Links and the host bridge plan must agree with each other and with canonical
# runtime interface/bridge facts.
links = topology["topology"].get("links")
assert isinstance(links, list) and links, "topology has no links"
bridge_nodes = {
    name for name, node in all_nodes.items() if node.get("kind") == "bridge"
}
assert "br-uplink0" in bridge_nodes, f"missing uplink bridge node: {sorted(bridge_nodes)}"
link_bridges = set()
used_bridge_nodes = set()
for link in links:
    labels = link.get("labels") or {}
    bridge = labels.get("clab.link.bridge")
    assert isinstance(bridge, str) and bridge, (
        f"link missing explicit clab.link.bridge: {link}"
    )
    link_bridges.add(bridge)
    endpoints = link.get("endpoints")
    assert isinstance(endpoints, list) and endpoints, f"link has no endpoints: {link}"
    for endpoint in endpoints:
        assert isinstance(endpoint, str) and ":" in endpoint, (
            f"malformed endpoint: {endpoint!r}"
        )
        node_name, iface = endpoint.split(":", 1)
        if node_name == "host":
            continue
        assert node_name in all_nodes, f"link references unknown node {node_name!r}"
        if node_name in linux_nodes:
            allowed = set(
                json.loads(linux_nodes[node_name]["labels"]["clab.interface.map"]).values()
            )
            assert iface in allowed, (
                f"link references {node_name}:{iface} not in canonical interface map "
                f"{sorted(allowed)}"
            )
        else:
            assert all_nodes[node_name].get("kind") == "bridge", (
                f"link references non-bridge non-linux node {node_name!r}"
            )
            used_bridge_nodes.add(node_name)

expected_linux_endpoints = {
    (target, iface["renderedIfName"]): iface
    for target, runtime_target in runtime_targets.items()
    for iface in runtime_target["interfaces"].values()
}
seen_linux_endpoints = []
canonical_bridge_to_rendered = {}
rendered_bridge_to_canonical = {}
for link in links:
    bridge = (link.get("labels") or {}).get("clab.link.bridge")
    linux_endpoints = []
    canonical_bridges = set()
    for endpoint in link["endpoints"]:
        node_name, iface = endpoint.split(":", 1)
        if node_name not in linux_nodes:
            continue
        key = (node_name, iface)
        assert key in expected_linux_endpoints, (
            f"link endpoint {endpoint!r} is not a canonical runtime interface"
        )
        seen_linux_endpoints.append(key)
        linux_endpoints.append(key)
        attach = expected_linux_endpoints[key].get("attach") or {}
        canonical_bridge = attach.get("bridge")
        if isinstance(canonical_bridge, str) and canonical_bridge:
            canonical_bridges.add(canonical_bridge)
    assert len(canonical_bridges) <= 1, (
        f"link mixes canonical bridge attachments: {sorted(canonical_bridges)}"
    )
    for canonical_bridge in canonical_bridges:
        assert canonical_bridge_to_rendered.setdefault(canonical_bridge, bridge) == bridge, (
            f"canonical bridge {canonical_bridge!r} split across rendered bridges"
        )
        assert rendered_bridge_to_canonical.setdefault(bridge, canonical_bridge) == canonical_bridge, (
            f"rendered bridge {bridge!r} merges canonical bridges"
        )
    if len(linux_endpoints) == 2:
        left, right = [expected_linux_endpoints[k] for k in linux_endpoints]
        assert (left.get("backingRef") or {}).get("id") == (
            right.get("backingRef") or {}
        ).get("id"), (
            f"link pairs interfaces with different canonical backing refs: "
            f"{linux_endpoints}"
        )

assert len(seen_linux_endpoints) == len(set(seen_linux_endpoints)), (
    "rendered topology attaches a canonical interface endpoint more than once"
)
assert set(seen_linux_endpoints) == set(expected_linux_endpoints), (
    f"rendered links do not cover canonical runtime interface endpoints: "
    f"missing={sorted(set(expected_linux_endpoints) - set(seen_linux_endpoints))} "
    f"invented={sorted(set(seen_linux_endpoints) - set(expected_linux_endpoints))}"
)
all_canonical_bridges = {
    iface["attach"]["bridge"]
    for runtime_target in runtime_targets.values()
    for iface in runtime_target["interfaces"].values()
    if isinstance(iface.get("attach"), dict)
    and isinstance(iface["attach"].get("bridge"), str)
    and iface["attach"]["bridge"]
}
assert set(canonical_bridge_to_rendered) == all_canonical_bridges, (
    f"rendered topology omits canonical bridge attachments: "
    f"{sorted(all_canonical_bridges - set(canonical_bridge_to_rendered))}"
)
assert set(canonical_bridge_to_rendered.values()) == set(bridges_list), (
    f"rendered bridge plan is not the canonical attachment bridge mapping: "
    f"only_canonical={sorted(set(canonical_bridge_to_rendered.values()) - set(bridges_list))} "
    f"only_plan={sorted(set(bridges_list) - set(canonical_bridge_to_rendered.values()))}"
)

assert len(bridges_list) == len(set(bridges_list)), "bridge list contains duplicates"
assert set(bridges_list) == link_bridges, (
    f"bridge plan bridges do not match topology link bridges: "
    f"only_plan={sorted(set(bridges_list) - link_bridges)} "
    f"only_links={sorted(link_bridges - set(bridges_list))}"
)
assert bridge_nodes == used_bridge_nodes, (
    f"topology bridge nodes not used by links: {sorted(bridge_nodes - used_bridge_nodes)}"
)
assert "br-uplink0" in bridges_list, "bridge plan missing host uplink bridge br-uplink0"
assert "bridgeNetworks" in bridges_a, "bridge plan missing host bridge network"
assert set(bridge_networks) <= set(bridges_list), (
    f"bridgeNetworks references bridges absent from bridge list: "
    f"{sorted(set(bridge_networks) - set(bridges_list))}"
)

expected_uplinks = {}
for target, runtime_target in runtime_targets.items():
    for logical, iface in runtime_target["interfaces"].items():
        host_uplink = iface.get("hostUplink")
        if isinstance(host_uplink, dict) and isinstance(host_uplink.get("bridge"), str):
            expected_uplinks[host_uplink["bridge"]] = host_uplink
assert expected_uplinks, "canonical fixture carries no host uplink bridge fact"
for bridge, expected in expected_uplinks.items():
    assert bridge in bridges_list, f"bridge plan missing canonical host bridge {bridge}"
    assert bridge_networks.get(bridge) == expected, (
        f"bridgeNetworks[{bridge!r}] does not match canonical hostUplink: "
        f"expected={expected} got={bridge_networks.get(bridge)}"
    )

for target, runtime_target in runtime_targets.items():
    for logical, iface in runtime_target["interfaces"].items():
        host_uplink = iface.get("hostUplink")
        if not isinstance(host_uplink, dict) or not host_uplink.get("bridge"):
            continue
        runtime_if = iface["renderedIfName"]
        expected_endpoint = f"{target}:{runtime_if}"
        matches = [
            link
            for link in links
            if expected_endpoint in link.get("endpoints", [])
            and (link.get("labels") or {}).get("clab.link.bridge")
            == host_uplink["bridge"]
        ]
        assert matches, (
            f"host uplink {expected_endpoint} not linked to bridge {host_uplink['bridge']}"
        )
        uplink_link = matches[0]
        assert any(
            endpoint.startswith(f"{host_uplink['bridge']}:")
            for endpoint in uplink_link["endpoints"]
        ), f"host uplink link does not attach bridge node {host_uplink['bridge']}"
        if isinstance(host_uplink.get("parent"), str) and host_uplink["parent"]:
            assert uplink_link["labels"].get("clab.host.parent") == host_uplink["parent"], (
                "host uplink link parent label diverges from canonical hostUplink.parent"
            )
            assert uplink_link["labels"].get("clab.host.interface"), (
                "host uplink link lacks resolved host interface label"
            )

# Firewall policy materialization: the comment-tagged rules on each node must
# be exactly the canonical firewall rules for that target (no invented/dropped
# canonical policy), and each canonical pair's interfaces/state must be present.
def firewall_prefix_family(entry):
    if isinstance(entry, str):
        return (6 if ":" in entry else 4), entry
    if isinstance(entry, dict):
        prefix = entry.get("prefix")
        if not isinstance(prefix, str) or not prefix:
            return None, None
        family = entry.get("family")
        if family not in (4, 6):
            family = 6 if ":" in prefix else 4
        return family, prefix
    return None, None


def firewall_family_applies(match, family):
    match_family = match.get("family", "any")
    if match_family == "any":
        return True
    if match_family in (family, str(family)):
        return True
    if family == 4 and match_family in ("ipv4", "ip"):
        return True
    if family == 6 and match_family in ("ipv6", "ip6"):
        return True
    return False


def firewall_match_predicates(match, family):
    proto = match.get("proto")
    proto_text = "" if proto in (None, "any") else str(proto).lower()
    raw_dports = match.get("dports")
    if raw_dports is None:
        ports = []
    elif isinstance(raw_dports, int):
        ports = [str(raw_dports)]
    elif isinstance(raw_dports, list):
        ports = [str(port) for port in raw_dports]
    else:
        ports = []
    predicates = []
    if proto_text in ("icmp", "icmpv4"):
        predicates.append("meta l4proto icmpv6" if family == 6 else "meta l4proto icmp")
    elif proto_text in ("icmpv6", "ipv6-icmp"):
        if family != 6:
            return None
        predicates.append("meta l4proto icmpv6")
    elif proto_text:
        predicates.append(f"{proto_text} dport" if ports else f"meta l4proto {proto_text}")
    if ports:
        if not proto_text:
            predicates.append("dport")
        for port in ports:
            predicates.append(("port", port))
    return predicates


def firewall_line_satisfies(line, predicates):
    for predicate in predicates:
        if isinstance(predicate, tuple) and predicate[0] == "port":
            if not re.search(
                r"(?<![0-9])" + re.escape(predicate[1]) + r"(?![0-9])", line
            ):
                return False
        elif isinstance(predicate, str):
            if predicate not in line:
                return False
        else:
            return False
    return True


canonical_firewall = {
    rule["target"]: rule for rule in bundle["canonical"]["canonicalFirewallRules"]
}
for target, node in linux_nodes.items():
    text = "\n".join(node.get("exec", []))
    rendered_comments = set(re.findall(r'comment "([^"]+)"', text))
    rule = canonical_firewall.get(target, {})
    expected_comments = set()
    for pair_group in ("forwardPairs", "inputPairs", "outputPairs"):
        for pair in rule.get(pair_group, []):
            comment = pair.get("comment")
            if not comment:
                continue
            expected_comments.add(comment)
            lines = [line for line in text.splitlines() if comment in line]
            assert lines, f"{target}: canonical firewall rule {comment!r} was not rendered"
            assert any("nft" in line for line in lines), (
                f"{target}: firewall rule {comment!r} was not rendered as nft"
            )
            if pair.get("iifname"):
                assert any(f'iifname "{pair["iifname"]}"' in line for line in lines), (
                    f"{target}: firewall rule {comment!r} lost iifname "
                    f"{pair['iifname']!r}"
                )
            if pair.get("oifname"):
                assert any(f'oifname "{pair["oifname"]}"' in line for line in lines), (
                    f"{target}: firewall rule {comment!r} lost oifname "
                    f"{pair['oifname']!r}"
                )
            if pair.get("connectionState"):
                assert any(
                    f"ct state {pair['connectionState']}" in line for line in lines
                ), f"{target}: firewall rule {comment!r} lost connection state"
            if pair.get("action"):
                assert any(f"counter {pair['action']}" in line for line in lines), (
                    f"{target}: firewall rule {comment!r} lost action "
                    f"{pair['action']!r}"
                )
            for source in pair.get("sourcePrefixes", []):
                prefix = source.get("prefix")
                assert prefix and any(prefix in line for line in lines), (
                    f"{target}: firewall rule {comment!r} lost source prefix {prefix!r}"
                )
            for match in pair.get("matches", []):
                proto = match.get("proto")
                dports = [str(port) for port in match.get("dports", [])]
                if proto in ("tcp", "udp") and dports:
                    assert any(
                        f"{proto} dport" in line
                        and all(port in line for port in dports)
                        for line in lines
                    ), (
                        f"{target}: firewall rule {comment!r} lost match "
                        f"{proto} dport {dports}"
                    )
                elif proto == "icmp":
                    assert any("meta l4proto icmp" in line for line in lines), (
                        f"{target}: firewall rule {comment!r} lost icmp match"
                    )
    assert rendered_comments == expected_comments, (
        f"{target}: rendered firewall policy comments differ from canonical rules: "
        f"missing={sorted(expected_comments - rendered_comments)} "
        f"invented={sorted(rendered_comments - expected_comments)}"
    )
    allowed_uncommented = {
        "ct state established,related accept",
        "ct state invalid drop",
        "iifname eth0 drop",
        "oifname eth0 drop",
    }
    for line in text.splitlines():
        if "add rule inet fw forward" not in line or 'comment "' in line:
            continue
        body = line.split("add rule inet fw forward", 1)[1]
        body = body.split("2>/dev/null", 1)[0].strip().strip("'\"\\")
        assert body in allowed_uncommented, (
            f"{target}: non-canonical uncommented forward rule rendered: {line}"
        )

    # Every canonical pair must have an exact matching rendered rule line; a
    # dropped pair/match/family or an invented line sharing a canonical comment
    # must fail even when another pair with the same comment still satisfies the
    # per-attribute checks above.
    rendered_rule_lines = [
        line
        for line in text.splitlines()
        if "add rule inet fw forward" in line and 'comment "' in line
    ]
    expected_rule_conditions = []
    seen_conditions = set()
    for pair_group in ("forwardPairs", "inputPairs", "outputPairs"):
        for pair in rule.get(pair_group, []):
            comment = pair.get("comment")
            if not comment:
                continue
            base = [f'comment "{comment}"']
            if pair.get("iifname"):
                base.append(f'iifname "{pair["iifname"]}"')
            if pair.get("oifname"):
                base.append(f'oifname "{pair["oifname"]}"')
            if pair.get("connectionState"):
                base.append(f'ct state {pair["connectionState"]}')
            if pair.get("action"):
                base.append(f'counter {pair["action"]}')
            source_entries = [
                firewall_prefix_family(entry)
                for entry in (pair.get("sourcePrefixes") or [])
            ]
            dest_entries = [
                firewall_prefix_family(entry)
                for entry in (pair.get("destinationPrefixes") or [])
            ]
            has_destination = bool(dest_entries)
            if source_entries:
                families = sorted(
                    {family for family, prefix in source_entries if family in (4, 6) and prefix}
                )
            elif dest_entries:
                families = sorted(
                    {family for family, prefix in dest_entries if family in (4, 6) and prefix}
                )
            else:
                family_field = pair.get("family")
                families = [family_field] if family_field in (4, 6) else [4, 6]
            raw_matches = pair.get("matches")
            explicit_matches = isinstance(raw_matches, list) and raw_matches != []
            traffic_type = pair.get("trafficType")
            for family in families:
                family_conditions = list(base)
                source_prefixes = [
                    prefix
                    for entry_family, prefix in source_entries
                    if entry_family == family and prefix
                ]
                if source_prefixes:
                    family_conditions.append(
                        f"ip{'6' if family == 6 else ''} saddr"
                    )
                    family_conditions.extend(source_prefixes)
                dest_prefixes = [
                    prefix
                    for entry_family, prefix in dest_entries
                    if entry_family == family and prefix
                ]
                if has_destination and not dest_prefixes:
                    continue
                if dest_prefixes:
                    family_conditions.append(
                        f"ip{'6' if family == 6 else ''} daddr"
                    )
                    family_conditions.extend(dest_prefixes)
                if explicit_matches:
                    applicable = [
                        match_item
                        for match_item in raw_matches
                        if isinstance(match_item, dict)
                        and firewall_family_applies(match_item, family)
                    ]
                    for match_item in applicable:
                        match_predicates = firewall_match_predicates(match_item, family)
                        if match_predicates is None:
                            continue
                        conditions = family_conditions + match_predicates
                        key = tuple(conditions)
                        if key in seen_conditions:
                            continue
                        seen_conditions.add(key)
                        expected_rule_conditions.append(
                            (
                                conditions,
                                f"{pair_group} {comment!r} family={family} "
                                f"{match_item.get('proto')} {match_item.get('dports')}",
                            )
                        )
                elif traffic_type == "dns":
                    for proto in ("udp", "tcp"):
                        match_predicates = firewall_match_predicates(
                            {"proto": proto, "dports": [53]}, family
                        )
                        conditions = family_conditions + (match_predicates or [])
                        key = tuple(conditions)
                        if key in seen_conditions:
                            continue
                        seen_conditions.add(key)
                        expected_rule_conditions.append(
                            (
                                conditions,
                                f"{pair_group} {comment!r} family={family} {proto} 53",
                            )
                        )
                else:
                    key = tuple(family_conditions)
                    if key in seen_conditions:
                        continue
                    seen_conditions.add(key)
                    expected_rule_conditions.append(
                        (
                            family_conditions,
                            f"{pair_group} {comment!r} family={family}",
                        )
                    )
    remaining_rule_lines = list(rendered_rule_lines)
    for conditions, description in expected_rule_conditions:
        matched_index = None
        for index, line in enumerate(remaining_rule_lines):
            if firewall_line_satisfies(line, conditions):
                matched_index = index
                break
        assert matched_index is not None, (
            f"{target}: canonical firewall pair has no matching rendered rule: "
            f"{description}; conditions={conditions}"
        )
        remaining_rule_lines.pop(matched_index)
    assert not remaining_rule_lines, (
        f"{target}: rendered commented forward rules not derived from canonical "
        f"pairs: {remaining_rule_lines[:3]}"
    )


# FS-315: one route authority per (family, table, destination) on each node.
def table_route_key(line: str):
    tokens = [token.strip("\"'\\") for token in line.split()]
    for index, token in enumerate(tokens):
        if token != "ip":
            continue
        cursor = index + 1
        family = "4"
        if cursor < len(tokens) and tokens[cursor] == "-6":
            family = "6"
            cursor += 1
        if cursor + 4 >= len(tokens):
            continue
        if tokens[cursor] != "route":
            continue
        if tokens[cursor + 1] not in ("replace", "add"):
            continue
        if tokens[cursor + 2] != "table":
            continue
        table = tokens[cursor + 3]
        destination = tokens[cursor + 4]
        if not table.isdigit() or not destination:
            continue
        return (family, table, destination)
    return None


for target, node in linux_nodes.items():
    seen = {}
    for line in "\n".join(node.get("exec", [])).splitlines():
        key = table_route_key(line)
        if key is not None:
            seen[key] = seen.get(key, 0) + 1
    duplicates = {key: count for key, count in seen.items() if count > 1}
    assert not duplicates, f"{target}: duplicate table route authority: {duplicates}"

# Canonical non-default IPv4 main-table routes must be materialized per target.
def normalize_route_prefix(value: str):
    try:
        return str(ipaddress.ip_network(value, strict=False))
    except ValueError:
        return value


def normalize_route_host(value: str):
    try:
        return str(ipaddress.ip_address(value))
    except ValueError:
        return value


rendered_main_routes = {}
for target, node in linux_nodes.items():
    entries = set()
    for line in "\n".join(node.get("exec", [])).splitlines():
        match = re.match(
            r"^ip( -6)? route replace (\S+) via (\S+) dev (\S+) onlink$",
            line.strip(),
        )
        if not match:
            continue
        family = 6 if match.group(1) else 4
        entries.add(
            (
                family,
                normalize_route_prefix(match.group(2)),
                normalize_route_host(match.group(3)),
                match.group(4),
            )
        )
    rendered_main_routes[target] = entries

for route in bundle["canonical"]["canonicalRoutes"]:
    target = route.get("target")
    dst = route.get("dst")
    gateway = route.get("gateway")
    if (
        target not in linux_nodes
        or route.get("family") != 4
        or route.get("policyOnly") is True
        or not isinstance(dst, str)
        or not isinstance(gateway, str)
        or not gateway
        or dst == "0.0.0.0/0"
    ):
        continue
    runtime_if = route.get("runtimeIfName") or route.get("interface")
    expected = (
        4,
        normalize_route_prefix(dst),
        normalize_route_host(gateway),
        runtime_if,
    )
    assert expected in rendered_main_routes[target], (
        f"{target}: canonical main-table route is not materialized: "
        f"dst={dst} via={gateway} dev={runtime_if}"
    )

# Canonical policy-table default routes on access nodes must be materialized.
access_targets = [
    target for target, record in runtime_targets.items() if record.get("role") == "access"
]
assert access_targets, "fixture carries no access targets"
for target in access_targets:
    node_text = "\n".join(linux_nodes[target].get("exec", []))
    expected_commands = []
    for iface in runtime_targets[target]["interfaces"].values():
        alloc = iface.get("policyRoutingAllocation")
        if not isinstance(alloc, dict) or not isinstance(alloc.get("tableId"), int):
            continue
        table = alloc["tableId"]
        runtime_if = iface["renderedIfName"]
        for route in (iface.get("routes") or {}).get("ipv4", []):
            gateway = route.get("via4")
            if route.get("dst") != "0.0.0.0/0" or not gateway:
                continue
            expected_commands.append(
                f"ip route replace table {table} 0.0.0.0/0 via {gateway} "
                f"dev {runtime_if} onlink"
            )
    assert expected_commands, f"{target}: fixture has no canonical default route to verify"
    for command in expected_commands:
        assert command in node_text, (
            f"{target}: canonical policy-table default route not rendered: {command}"
        )

assert sidecar.get("kind") == "containerlab-selector-interface-relation-audit"
assert set(sidecar.get("nodes", {})) == set(linux_nodes), (
    "selector interface relation audit nodes do not match rendered router nodes"
)
for target, record in sidecar["nodes"].items():
    labels = linux_nodes[target]["labels"]
    runtime_target = runtime_targets[target]
    runtime_names = {
        iface["renderedIfName"] for iface in runtime_target["interfaces"].values()
    }
    expected_relations = {}
    for forwarding_rule in (runtime_target.get("forwardingIntent") or {}).get("rules", []):
        cardinality = forwarding_rule.get("relationCardinality")
        if not isinstance(cardinality, dict) or cardinality.get("unit") != "selector-forwarding-rule":
            continue
        for side_name in ("from", "to"):
            endpoint = forwarding_rule.get(side_name)
            if not isinstance(endpoint, dict):
                continue
            runtime_if = endpoint.get("runtimeInterface")
            if not isinstance(runtime_if, str) or runtime_if not in runtime_names:
                continue
            expected_relations.setdefault(runtime_if, []).append(
                {
                    "side": side_name,
                    "runtimeInterface": runtime_if,
                    "nodeRole": runtime_target.get("role"),
                    "relationId": forwarding_rule.get("relationId"),
                    "relationComment": forwarding_rule.get("comment"),
                    "relationAction": forwarding_rule.get("action"),
                    "relationDirection": forwarding_rule.get("direction"),
                    "relationPurpose": endpoint.get("relationPurpose"),
                    "hostFacing": endpoint.get("hostFacing"),
                    "backingRef": endpoint.get("backingRef"),
                    "lane": endpoint.get("lane"),
                    "relationCardinality": cardinality,
                }
            )
    assert record["relations"] == expected_relations, (
        f"{target}: selector audit relations diverge from canonical forwarding rules: "
        f"expected={expected_relations} got={record['relations']}"
    )
    canonical = json.dumps(record["relations"], sort_keys=True, separators=(",", ":"))
    digest = hashlib.sha256(canonical.encode()).hexdigest()
    assert record.get("sha256") == digest, (
        f"{target}: sidecar audit record digest is wrong"
    )
    assert record.get("interfaceCount") == len(expected_relations), (
        f"{target}: sidecar audit interface count is wrong"
    )
    assert labels.get("clab.selector.interface.relation.audit.sha256") == digest, (
        f"{target}: sidecar audit digest does not match rendered label"
    )
    assert labels.get("clab.selector.interface.relation.audit.file") == sidecar_a_path.name, (
        f"{target}: sidecar audit filename label does not match sidecar path"
    )
    assert int(labels.get("clab.selector.interface.relation.audit.record.count", "-1")) == sum(
        len(v) for v in record["relations"].values()
    ), f"{target}: sidecar audit record count label is wrong"

print("PASS clab semantic render assertions")
PY

# A canonical bundle missing a required canonical collection must fail closed.
"${contract_python}" - "$bundle" "${tmp}/missing-collection.json" <<'PY'
import json
import sys
from pathlib import Path

bundle = json.loads(Path(sys.argv[1]).read_text())
del bundle["canonical"]["canonicalSites"]
Path(sys.argv[2]).write_text(json.dumps(bundle))
PY
mkdir -p "${tmp}/missing"
if run_clab_with "${tmp}/missing-collection.json" "${tmp}/missing/fabric.yml" "${tmp}/missing/bridges.nix" >"${tmp}/missing/log" 2>&1; then
  echo "FAIL clab contract: bundle missing canonicalSites was accepted" >&2
  exit 1
fi
grep -q 'canonicalSites' "${tmp}/missing/log" || { echo "FAIL clab contract: missing-collection failure did not name canonicalSites" >&2; cat "${tmp}/missing/log" >&2; exit 1; }
[[ ! -e "${tmp}/missing/fabric.yml" && ! -e "${tmp}/missing/bridges.nix" ]] || { echo "FAIL clab contract: missing-collection input released partial artifacts" >&2; exit 1; }

# FS-230: a return rule without a connection-state restriction must fail closed
# before any topology/bridge artifact is released.
"${contract_python}" - "$bundle" "${tmp}/bad-return.json" <<'PY'
import json
import sys
from pathlib import Path

bundle = json.loads(Path(sys.argv[1]).read_text())
pair = bundle["canonical"]["canonicalFirewallRules"][0]["inputPairs"][0]
pair["returnRule"] = True
pair.pop("connectionState", None)
Path(sys.argv[2]).write_text(json.dumps(bundle))
PY
mkdir -p "${tmp}/bad-return"
if run_clab_with "${tmp}/bad-return.json" "${tmp}/bad-return/fabric.yml" "${tmp}/bad-return/bridges.nix" >"${tmp}/bad-return/log" 2>&1; then
  echo "FAIL clab contract: return rule without connectionState was accepted" >&2
  exit 1
fi
grep -q 'FS-230' "${tmp}/bad-return/log" && grep -q 'connection-state' "${tmp}/bad-return/log" || { echo "FAIL clab contract: return-rule failure did not report FS-230 connection-state" >&2; cat "${tmp}/bad-return/log" >&2; exit 1; }
[[ ! -e "${tmp}/bad-return/fabric.yml" && ! -e "${tmp}/bad-return/bridges.nix" ]] || { echo "FAIL clab contract: return-rule input released partial artifacts" >&2; exit 1; }

# A raw CPM payload is not a canonical renderer input and must fail closed.
CLAB_RAW_INTENT_PATH="${example}/intent.nix" \
CLAB_RAW_INVENTORY_PATH="${example}/inventory-nixos.nix" \
nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file \
  --override-input network-labs "path:${network_workspace_root}/network-labs" \
  --override-input network-forwarding-model "path:${network_workspace_root}/network-forwarding-model" \
  --override-input network-compiler "path:${network_workspace_root}/network-compiler" \
  "path:${network_workspace_root}/network-control-plane-model#lib.x86_64-linux" --apply '
    lib: lib.compileAndBuildFromPaths {
      inputPath = builtins.getEnv "CLAB_RAW_INTENT_PATH";
      inventoryPath = builtins.getEnv "CLAB_RAW_INVENTORY_PATH";
    }
  ' > "${tmp}/raw-cpm.json" 2>"${tmp}/raw-cpm.err"
mkdir -p "${tmp}/raw"
if run_clab_with "${tmp}/raw-cpm.json" "${tmp}/raw/bad.yml" "${tmp}/raw/bad.nix" >"${tmp}/raw.log" 2>&1; then
  echo "FAIL clab contract: raw CPM payload was accepted" >&2
  exit 1
fi
grep -q 'GAMP-MODEL-BOUNDARY-VIOLATION' "${tmp}/raw.log" && grep -q 'FS-310' "${tmp}/raw.log" || { echo "FAIL clab contract: raw CPM failure did not report the FS-310 boundary violation" >&2; cat "${tmp}/raw.log" >&2; exit 1; }
[[ ! -e "${tmp}/raw/bad.yml" && ! -e "${tmp}/raw/bad.nix" ]] || { echo "FAIL clab contract: raw CPM produced partial artifacts" >&2; exit 1; }
echo "PASS clab render contract (construction-only: canonical node/interface/link/bridge/firewall/route mapping, deterministic artifacts, fail-closed canonical/return-rule/raw-CPM negatives)"
