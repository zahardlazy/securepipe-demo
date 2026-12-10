#!/usr/bin/env python3
"""Single source of truth for the C1NE10 on-prem VLAN topology."""

from __future__ import annotations

from dataclasses import dataclass
import ipaddress
from typing import Iterable


@dataclass(frozen=True)
class Zone:
    vlan_id: int
    name: str
    subnet: str
    gateway: str
    interface: str


@dataclass(frozen=True)
class Host:
    name: str
    zone: Zone
    ip: str
    role: str


@dataclass(frozen=True)
class Flow:
    sources: tuple[str, ...]
    destination: str
    protocol: str
    ports: tuple[int, ...]
    description: str


ZONES: tuple[Zone, ...] = (
    Zone(10, "Dev", "192.168.1.0/24", "192.168.1.1", "vlan10"),
    Zone(100, "Security Infra", "192.168.10.0/24", "192.168.10.1", "vlan100"),
    Zone(200, "Prod Cloud", "192.168.20.0/24", "192.168.20.1", "vlan200"),
)

ZONE_BY_ID = {zone.vlan_id: zone for zone in ZONES}

HOSTS: tuple[Host, ...] = (
    Host("dev", ZONE_BY_ID[10], "192.168.1.50", "Developer workstation"),
    Host("gitlab", ZONE_BY_ID[100], "192.168.10.10", "GitLab CE / SSH / HTTPS"),
    Host("ci", ZONE_BY_ID[100], "192.168.10.15", "Ephemeral CI runner"),
    Host("vault", ZONE_BY_ID[100], "192.168.10.20", "Vault / KMS"),
    Host("security", ZONE_BY_ID[100], "192.168.10.30", "SonarQube / DefectDojo"),
    Host("harbor", ZONE_BY_ID[100], "192.168.10.40", "Harbor registry"),
    Host("k3s-control", ZONE_BY_ID[200], "192.168.20.100", "K3s control plane / Kyverno"),
    Host("k3s-worker-1", ZONE_BY_ID[200], "192.168.20.101", "K3s worker"),
    Host("k3s-worker-2", ZONE_BY_ID[200], "192.168.20.102", "K3s worker"),
    Host("k3s-worker-3", ZONE_BY_ID[200], "192.168.20.103", "K3s worker"),
    # A second physical machine: its VLAN 200 is the same 802.1Q segment, carried
    # over an encrypted tunnel (onprem/multihost).
    Host("k3s-worker-m2", ZONE_BY_ID[200], "192.168.20.104", "K3s worker on machine 2"),
)

HOST_BY_NAME = {host.name: host for host in HOSTS}
HOST_BY_IP = {host.ip: host for host in HOSTS}

FLOWS: tuple[Flow, ...] = (
    Flow(("dev",), "192.168.10.10", "tcp", (22, 443), "Developer to GitLab SSH/HTTPS"),
    Flow(("ci",), "192.168.10.20", "tcp", (8200,), "CI to Vault API/KMS"),
    Flow(("ci",), "192.168.10.30", "tcp", (8080, 9000), "CI scan reports to security servers"),
    Flow(("ci",), "192.168.10.40", "tcp", (443, 4443), "CI pushes signed artifacts to Harbor"),
    Flow(("gitlab", "ci"), "192.168.20.100", "tcp", (6443,), "SCM/runner deploys through K3s API"),
    Flow(("dev",), "192.168.20.101", "tcp", (80, 443), "Developer to application ingress (worker 1)"),
    Flow(("dev",), "192.168.20.102", "tcp", (80, 443), "Developer to application ingress (worker 2)"),
    Flow(("dev",), "192.168.20.103", "tcp", (80, 443), "Developer to application ingress (worker 3)"),
    Flow(("dev",), "192.168.20.104", "tcp", (80, 443), "Developer to application ingress (machine 2)"),
    Flow(("k3s-control", "k3s-worker-1", "k3s-worker-2", "k3s-worker-3", "k3s-worker-m2"), "192.168.10.40", "tcp", (443,), "K3s pulls signed artifacts from Harbor"),
)

PROBE_PORTS: dict[str, tuple[int, ...]] = {
    "gitlab": (22, 80, 443),
    "vault": (8200,),
    "security": (8080, 9000),
    "harbor": (80, 443, 4443),
    "k3s-control": (6443, 10250),
}


def validate_topology() -> list[str]:
    """Return topology validation errors; an empty list means the model is valid."""
    errors: list[str] = []
    if len(ZONE_BY_ID) != len(ZONES):
        errors.append("duplicate VLAN ID")
    networks: list[ipaddress.IPv4Network] = []
    for zone in ZONES:
        try:
            network = ipaddress.ip_network(zone.subnet, strict=True)
            gateway = ipaddress.ip_address(zone.gateway)
        except ValueError as exc:
            errors.append(f"VLAN {zone.vlan_id}: {exc}")
            continue
        if gateway not in network:
            errors.append(f"VLAN {zone.vlan_id}: gateway is outside subnet")
        networks.append(network)
    for index, left in enumerate(networks):
        for right in networks[index + 1:]:
            if left.overlaps(right):
                errors.append(f"overlapping subnets: {left} and {right}")
    if len(HOST_BY_IP) != len(HOSTS):
        errors.append("duplicate host address")
    for host in HOSTS:
        if ipaddress.ip_address(host.ip) not in ipaddress.ip_network(host.zone.subnet):
            errors.append(f"{host.name}: address is outside VLAN {host.zone.vlan_id}")
        if host.ip == host.zone.gateway:
            errors.append(f"{host.name}: host address conflicts with gateway")
    assigned = set(HOST_BY_IP)
    for flow in FLOWS:
        if flow.destination not in assigned:
            errors.append(f"flow destination is unassigned: {flow.destination}")
        for source in flow.sources:
            if source not in HOST_BY_NAME:
                errors.append(f"flow source is unassigned: {source}")
        if flow.protocol != "tcp" or not flow.ports or any(not 1 <= port <= 65535 for port in flow.ports):
            errors.append(f"invalid flow: {flow.description}")
    return errors


def firewall_decision(
    source_ip: str,
    destination_ip: str,
    destination_port: int | None,
    protocol: str = "tcp",
) -> tuple[str, str]:
    """Evaluate the lab's stateful, default-deny inter-zone policy."""
    try:
        source = ipaddress.ip_address(source_ip)
        destination = ipaddress.ip_address(destination_ip)
    except ValueError:
        return "deny", "invalid or unassigned address"

    source_host = HOST_BY_IP.get(str(source))
    destination_host = HOST_BY_IP.get(str(destination))
    if source_host is None or (destination_host is None and str(destination) not in {z.gateway for z in ZONES}):
        return "deny", "invalid or unassigned address"

    if destination_host is None:
        gateway_zone = next((zone for zone in ZONES if zone.gateway == str(destination)), None)
        if gateway_zone is None:
            return "deny", "invalid or unassigned address"
        if source_host.zone == gateway_zone and protocol == "icmp":
            return "allow", "same-zone gateway ICMP"
        return "deny", "gateway access is not explicitly allowed"

    if source_host.zone == destination_host.zone:
        return "allow", "same-zone stateful traffic"

    if protocol != "tcp" or destination_port is None:
        return "deny", "inter-zone protocol is not explicitly allowed"
    for flow in FLOWS:
        if (
            source_host.name in flow.sources
            and destination_host.ip == flow.destination
            and flow.protocol == protocol
            and destination_port in flow.ports
        ):
            return "allow", flow.description
    return "deny", "no matching inter-zone allow rule"


def probe_specs() -> list[dict[str, object]]:
    """Return deterministic Docker probe specifications for every zone/service."""
    specs: list[dict[str, object]] = []
    for host in HOSTS:
        if host.name not in PROBE_PORTS and host.name not in {"dev", "ci", "prod"}:
            continue
        specs.append({
            "name": host.name,
            "container": f"sp-{host.name}",
            "ip": host.ip,
            "zone_vlan": host.zone.vlan_id,
            "gateway": host.zone.gateway,
            "network": f"sp_vlan{host.zone.vlan_id}",
            "ports": list(PROBE_PORTS.get(host.name, ())),
            "role": host.role,
        })
    # The source document allows worker addresses .101-.103; the acceptance lab
    # instantiates .101 and keeps .102-.103 reserved for later real node attachment.
    specs.append({
        "name": "prod",
        "container": "sp-prod",
        "ip": "192.168.20.101",
        "zone_vlan": 200,
        "gateway": "192.168.20.1",
        "network": "sp_vlan200",
        "ports": [],
        "role": "Production-zone test client",
    })
    return specs


def iter_ports(flows: Iterable[Flow]) -> Iterable[int]:
    for flow in flows:
        yield from flow.ports
