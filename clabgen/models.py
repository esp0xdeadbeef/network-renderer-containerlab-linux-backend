from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Any


@dataclass
class ControlModuleModel:
    name: str
    logical_id: str
    kind: str
    spec: Dict[str, Any] = field(default_factory=dict)


@dataclass
class EquipmentModuleModel:
    name: str
    kind: str
    spec: Dict[str, Any] = field(default_factory=dict)


@dataclass
class InterfaceModel:
    name: str
    addr4: Optional[str] = None
    addr6: Optional[str] = None
    ll6: Optional[str] = None
    routes: Dict[str, List[Dict[str, Any]]] = field(
        default_factory=lambda: {"ipv4": [], "ipv6": []}
    )
    kind: Optional[str] = None
    upstream: Optional[str] = None
    tenant: Optional[str] = None
    overlay: Optional[str] = None
    attach_bridge: Optional[str] = None
    host_uplink: Dict[str, Any] = field(default_factory=dict)
    lane: Dict[str, Any] = field(default_factory=dict)
    uplinks: List[str] = field(default_factory=list)
    policy_routing_allocation: Dict[str, Any] = field(default_factory=dict)
    dns_resolver: Dict[str, Any] = field(default_factory=dict)
    runtime_if_name: Optional[str] = None
    explicit_role: Dict[str, Any] = field(default_factory=dict)
    backing_ref: Dict[str, Any] = field(default_factory=dict)
    # FS-320-HDS-050-SDS-010-SMS-010: the attachment surface the model named, carried as
    # a record rather than re-derived. Empty means the model did not name one.
    attachment_surface: Dict[str, Any] = field(default_factory=dict)


@dataclass
class NodeModel:
    name: str
    role: str
    routing_domain: str
    interfaces: Dict[str, InterfaceModel]
    routing_mode: str
    bgp: Dict[str, Any] = field(default_factory=dict)
    containers: List[str] = field(default_factory=list)
    isolated: bool = False
    control_modules: Dict[str, ControlModuleModel] = field(default_factory=dict)
    equipment_modules: Dict[str, EquipmentModuleModel] = field(default_factory=dict)
    route_intents: List[Dict[str, Any]] = field(default_factory=list)
    policy_intents: List[Dict[str, Any]] = field(default_factory=list)
    nat_intents: List[Dict[str, Any]] = field(default_factory=list)
    services: Dict[str, Any] = field(default_factory=dict)
    advertisements: Dict[str, Any] = field(default_factory=dict)
    loopback4: Optional[str] = None
    loopback6: Optional[str] = None
    egress_intent: Dict[str, Any] = field(default_factory=dict)
    nat_intent: Dict[str, Any] = field(default_factory=dict)
    forwarding_intent: Dict[str, Any] = field(default_factory=dict)
    runtime_origin_egress: Dict[str, Any] = field(default_factory=dict)
    route_selection_rules: List[Dict[str, Any]] = field(default_factory=list)


@dataclass
class LinkModel:
    name: str
    kind: str
    endpoints: Dict[str, Dict[str, Any]]
    bridge: Optional[str] = None
    host_uplink: Dict[str, Any] = field(default_factory=dict)
    lane: Dict[str, Any] = field(default_factory=dict)
    lane_meta: Dict[str, Any] = field(default_factory=dict)
    uplinks: List[str] = field(default_factory=list)
    overlay: Optional[str] = None


@dataclass
class SiteModel:
    enterprise: str
    site: str
    nodes: Dict[str, NodeModel]
    links: Dict[str, LinkModel]
    single_access: str
    domains: Dict[str, Any]
    raw_policy: Dict[str, Any] = field(default_factory=dict)
    raw_nat: Dict[str, Any] = field(default_factory=dict)
    raw_links: Dict[str, Any] = field(default_factory=dict)
    raw_ownership: Dict[str, Any] = field(default_factory=dict)
    raw_domains: Dict[str, Any] = field(default_factory=dict)
    raw_transport: Dict[str, Any] = field(default_factory=dict)
    renderer_inventory: Dict[str, Any] = field(default_factory=dict)
    provider_zone_map: Dict[str, str] = field(default_factory=dict)
    solver_meta: Dict[str, Any] = field(default_factory=dict)
    bridge_networks: Dict[str, Any] = field(default_factory=dict)
    bridge_control_modules: Dict[str, ControlModuleModel] = field(default_factory=dict)
    host_nat: Dict[str, Any] = field(default_factory=dict)
    policy_node_name: str = ""
    upstream_selector_node_name: str = ""
    tenant_prefix_owners: Dict[str, Any] = field(default_factory=dict)
