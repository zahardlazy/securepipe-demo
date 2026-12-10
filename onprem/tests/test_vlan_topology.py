#!/usr/bin/env python3
"""Contract tests for the C1NE10 VLAN 10/100/200 topology."""

from __future__ import annotations

import importlib.util
import ipaddress
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
MODULE_PATH = ROOT / "onprem" / "vlan-lab" / "topology.py"


def load_topology():
    if not MODULE_PATH.is_file():
        raise AssertionError(f"missing topology implementation: {MODULE_PATH}")
    spec = importlib.util.spec_from_file_location("securepipe_vlan_topology", MODULE_PATH)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load topology implementation: {MODULE_PATH}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class VlanTopologyTests(unittest.TestCase):
    def setUp(self):
        self.topology = load_topology()

    def test_document_zone_mapping_is_exact(self):
        zones = {zone.vlan_id: zone for zone in self.topology.ZONES}
        self.assertEqual(set(zones), {10, 100, 200})
        self.assertEqual(
            [(zones[10].subnet, zones[10].gateway),
             (zones[100].subnet, zones[100].gateway),
             (zones[200].subnet, zones[200].gateway)],
            [("192.168.1.0/24", "192.168.1.1"),
             ("192.168.10.0/24", "192.168.10.1"),
             ("192.168.20.0/24", "192.168.20.1")],
        )
        self.assertEqual(
            [zones[10].name, zones[100].name, zones[200].name],
            ["Dev", "Security Infra", "Prod Cloud"],
        )

    def test_document_host_addresses_are_exact(self):
        hosts = {host.name: host for host in self.topology.HOSTS}
        expected = {
            "dev": "192.168.1.50",
            "gitlab": "192.168.10.10",
            "ci": "192.168.10.15",
            "vault": "192.168.10.20",
            "security": "192.168.10.30",
            "harbor": "192.168.10.40",
            "k3s-control": "192.168.20.100",
            "k3s-worker-1": "192.168.20.101",
            "k3s-worker-2": "192.168.20.102",
            "k3s-worker-3": "192.168.20.103",
            "k3s-worker-m2": "192.168.20.104",
        }
        self.assertEqual({name: host.ip for name, host in hosts.items()}, expected)
        for host in hosts.values():
            self.assertIn(ipaddress.ip_address(host.ip), ipaddress.ip_network(host.zone.subnet))

    def test_subnets_do_not_overlap(self):
        networks = [ipaddress.ip_network(zone.subnet) for zone in self.topology.ZONES]
        for index, left in enumerate(networks):
            for right in networks[index + 1:]:
                self.assertFalse(left.overlaps(right))
        self.assertEqual(self.topology.validate_topology(), [])

    def test_developer_can_reach_only_gitlab_ssh_and_https(self):
        for port in (22, 443):
            decision, _ = self.topology.firewall_decision(
                "192.168.1.50", "192.168.10.10", port
            )
            self.assertEqual(decision, "allow")
        for port in (80, 8200, 6443, 4443):
            decision, _ = self.topology.firewall_decision(
                "192.168.1.50", "192.168.10.10", port
            )
            self.assertEqual(decision, "deny")

    def test_ci_can_reach_documented_security_services(self):
        allowed = [
            ("192.168.10.20", 8200),
            ("192.168.10.30", 9000),
            ("192.168.10.30", 8080),
            ("192.168.10.40", 443),
            ("192.168.10.40", 4443),
            ("192.168.20.100", 6443),
        ]
        for destination, port in allowed:
            with self.subTest(destination=destination, port=port):
                decision, _ = self.topology.firewall_decision(
                    "192.168.10.15", destination, port
                )
                self.assertEqual(decision, "allow")

    def test_production_can_pull_only_from_harbor_https(self):
        decision, _ = self.topology.firewall_decision(
            "192.168.20.100", "192.168.10.40", 443
        )
        self.assertEqual(decision, "allow")
        for destination, port in [
            ("192.168.10.10", 443),
            ("192.168.10.20", 8200),
            ("192.168.10.40", 4443),
            ("192.168.1.50", 443),
        ]:
            with self.subTest(destination=destination, port=port):
                decision, _ = self.topology.firewall_decision(
                    "192.168.20.101", destination, port
                )
                self.assertEqual(decision, "deny")

    def test_machine_two_node_gets_production_policy_only(self):
        # sp-node-m2 on the second machine: Harbor HTTPS out, developer ingress in, nothing else
        allow = self.topology.firewall_decision("192.168.20.104", "192.168.10.40", 443)[0]
        self.assertEqual(allow, "allow")
        for destination, port in [("192.168.10.10", 443), ("192.168.10.20", 8200),
                                  ("192.168.10.30", 8080), ("192.168.1.50", 22)]:
            with self.subTest(destination=destination, port=port):
                self.assertEqual(self.topology.firewall_decision("192.168.20.104", destination, port)[0], "deny")
        for port, expected in [(80, "allow"), (443, "allow"), (22, "deny")]:
            with self.subTest(ingress=port):
                self.assertEqual(self.topology.firewall_decision("192.168.1.50", "192.168.20.104", port)[0], expected)

    def test_same_zone_traffic_is_allowed(self):
        decision, _ = self.topology.firewall_decision(
            "192.168.10.15", "192.168.10.30", 9000
        )
        self.assertEqual(decision, "allow")

    def test_unlisted_inter_zone_traffic_is_denied(self):
        denied = [
            ("192.168.1.50", "192.168.20.100", 6443),
            ("192.168.20.101", "192.168.10.10", 443),
            ("192.168.10.15", "192.168.1.50", 22),
            ("192.168.10.40", "192.168.20.101", 443),
        ]
        for source, destination, port in denied:
            with self.subTest(source=source, destination=destination, port=port):
                decision, _ = self.topology.firewall_decision(source, destination, port)
                self.assertEqual(decision, "deny")

    def test_gateway_icmp_is_allowed_but_inter_zone_icmp_is_denied(self):
        for source, gateway in [
            ("192.168.1.50", "192.168.1.1"),
            ("192.168.10.15", "192.168.10.1"),
            ("192.168.20.101", "192.168.20.1"),
        ]:
            with self.subTest(source=source, gateway=gateway):
                decision, _ = self.topology.firewall_decision(source, gateway, None, "icmp")
                self.assertEqual(decision, "allow")
        decision, _ = self.topology.firewall_decision(
            "192.168.1.50", "192.168.20.100", None, "icmp"
        )
        self.assertEqual(decision, "deny")

    def test_invalid_or_unassigned_addresses_fail_closed(self):
        for source, destination, port in [
            ("not-an-ip", "192.168.10.10", 443),
            ("192.168.99.10", "192.168.10.10", 443),
            ("192.168.1.50", "192.168.10.99", 443),
        ]:
            with self.subTest(source=source, destination=destination):
                decision, reason = self.topology.firewall_decision(source, destination, port)
                self.assertEqual(decision, "deny")
                self.assertIn("unassigned", reason)

    def test_probe_specs_cover_all_three_zones(self):
        specs = self.topology.probe_specs()
        self.assertEqual({spec["name"] for spec in specs}, {
            "dev", "ci", "prod", "gitlab", "vault", "security", "harbor", "k3s-control"
        })
        by_name = {spec["name"]: spec for spec in specs}
        self.assertEqual(by_name["dev"]["zone_vlan"], 10)
        self.assertEqual(by_name["ci"]["zone_vlan"], 100)
        self.assertEqual(by_name["prod"]["zone_vlan"], 200)
        self.assertEqual(by_name["gitlab"]["ports"], [22, 80, 443])
        self.assertEqual(by_name["vault"]["ports"], [8200])
        self.assertEqual(by_name["harbor"]["ports"], [80, 443, 4443])
        self.assertEqual(by_name["k3s-control"]["ports"], [6443, 10250])


if __name__ == "__main__":
    unittest.main(verbosity=2)
