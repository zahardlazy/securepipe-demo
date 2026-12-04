#!/usr/bin/env python3
"""onprem/tests/test_pfsense_config.py - the emitted pfSense policy must equal
the lab model in onprem/vlan-lab/topology.py.

This suite needs no install media and no running guest: it checks the artifact
that gets loaded into the firewall. The runtime proof (gateways answering, the
trunk membership, a refused cross-zone connect) is onprem/tests/test_pfsense_vm.sh,
which skips until the Netgate Installer image exists.

The interesting direction is the second one: not just "every allowed flow has a
rule" but "every rule the model does not allow is absent". A firewall config
that passes the first check and fails the second is how a lab quietly turns into
default-allow.
"""
import ipaddress
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as ET

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "onprem" / "vlan-lab"))
import topology  # noqa: E402

GEN = REPO / "onprem" / "pfsense" / "gen-config.py"


def load_generator():
    spec = importlib.util.spec_from_file_location("gen_config", GEN)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def parse_rules(root):
    """[(iface, type, proto, src_net, dst_net, dport, descr)] in file order."""
    out = []
    for rule in root.find("filter").findall("rule"):
        iface = rule.findtext("interface")
        kind = rule.findtext("type")
        proto = rule.findtext("protocol", "all")
        src = rule.find("source").findtext("address") or "any"
        dst = rule.find("destination").findtext("address") or "any"
        dport = (rule.find("destination").findtext("port") or "").strip()
        out.append({
            "iface": iface, "type": kind, "proto": proto,
            "src": ipaddress.ip_network(src if "/" in src else f"{src}/32")
                   if src != "any" else None,
            "dst": ipaddress.ip_network(dst if "/" in dst else f"{dst}/32")
                   if dst != "any" else None,
            "dport": int(dport) if dport.isdigit() else None,
            "descr": rule.findtext("descr", ""),
        })
    return out


def effective(rules, iface, proto, src_ip, dst_ip, dst_port):
    """First-match-wins, the way pf evaluates an anchored rule set."""
    for r in rules:
        if r["iface"] != iface:
            continue
        if r["proto"] not in ("all", proto):
            continue
        if r["src"] is not None and ipaddress.ip_address(src_ip) not in r["src"]:
            continue
        if r["dst"] is not None and ipaddress.ip_address(dst_ip) not in r["dst"]:
            continue
        if r["dport"] is not None and r["dport"] != dst_port:
            continue
        return r["type"]
    # No rule matched. With disabledefaultrules there is no implicit allow, and
    # the generated explicit block is the last rule on the interface anyway.
    return "block"


class PfSenseConfigTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.gen = load_generator()
        cls.root = cls.gen.build().getroot()
        cls.rules = parse_rules(cls.root)
        cls.iface_by_vlan = {
            z.vlan_id: cls.gen.zone_iface(i) for i, z in enumerate(topology.ZONES)
        }

    def test_cli_writes_parseable_xml(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "config.xml"
            proc = subprocess.run([sys.executable, str(GEN), "--out", str(out)],
                                  text=True, capture_output=True, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(ET.fromstring(out.read_text()).tag, "pfsense")
            self.assertIn("allow rules", proc.stdout)

    def test_base_config_with_a_dtd_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "base.xml"
            base.write_text('<!DOCTYPE p [<!ENTITY a "b">]><pfsense>&a;</pfsense>')
            with self.assertRaises(SystemExit):
                self.gen.read_config(str(base))

    def test_zones_are_vlan_children_of_the_trunk_nic(self):
        vlans = {v.findtext("vlanif"): v for v in self.root.find("vlans")}
        self.assertEqual(set(vlans), {f"em1.{z.vlan_id}" for z in topology.ZONES})
        for zone in topology.ZONES:
            node = vlans[zone.interface.replace("vlan", f"{self.gen.LAN_NIC}.")]
            self.assertEqual(node.findtext("if"), self.gen.LAN_NIC)
            self.assertEqual(node.findtext("tag"), str(zone.vlan_id))
            iface = self.root.find("interfaces").find(self.iface_by_vlan[zone.vlan_id])
            self.assertIsNotNone(iface, f"no alias for VLAN {zone.vlan_id}")
            self.assertEqual(iface.findtext("if"), f"{self.gen.LAN_NIC}.{zone.vlan_id}")
            self.assertEqual(iface.findtext("ipaddr"), zone.gateway)
            self.assertEqual(iface.findtext("subnet"), str(ipaddress.ip_network(zone.subnet).prefixlen))

    def test_default_deny_is_actual_not_implied(self):
        self.assertIsNotNone(self.root.find("system/webgui/noantilockout"),
                             "pfSense would add an anti-lockout pass rule")
        for iface in list(self.iface_by_vlan.values()) + ["wan"]:
            on_iface = [r for r in self.rules if r["iface"] == iface]
            self.assertTrue(on_iface, f"{iface} has no rules at all")
            last = on_iface[-1]
            self.assertEqual(last["type"], "block",
                             f"{iface}: the last rule must be the default deny")
            self.assertEqual((last["proto"], last["src"], last["dst"], last["dport"]),
                             ("all", None, None, None), f"{iface}: default deny must match all")

    def test_merge_replaces_policy_and_keeps_identity(self):
        base = ET.fromstring(
            "<pfsense><version>24.6</version><system><hostname>pfSense</hostname>"
            "<user><name>admin</name><bcrypt-hash>factory</bcrypt-hash></user>"
            "<webgui><protocol>https</protocol></webgui></system>"
            "<dhcpd><lan><enable/></lan></dhcpd><filter><rule><type>pass</type>"
            "<descr>Default allow LAN to any rule</descr></rule></filter></pfsense>")
        out = self.gen.merge(base, "$2b$new")
        self.assertEqual(out.findtext("version"), "24.6")
        self.assertEqual(out.findtext("system/user/bcrypt-hash"), "$2b$new")
        self.assertIsNone(out.find("dhcpd/lan"))
        self.assertEqual(len(out.findall("filter")), 1)
        self.assertEqual(parse_rules(out), self.rules)
        trackers = [r.findtext("tracker") for r in out.findall("filter/rule")]
        self.assertEqual(len(trackers), len(set(trackers)))

    def test_xml_shape_pfsense_can_read(self):
        self.assertEqual(len(self.root.findall("interfaces")), 1)
        self.assertEqual(self.root.find("interfaces/wan").findtext("gateway"),
                         self.root.find("gateways/gateway_item").findtext("name"))
        for tag in ("blockpriv", "blockbogons"):
            self.assertEqual(self.root.findall(f".//{tag}"), [], f"{tag} present means enabled")
        for node in self.root.findall("filter/rule/*/address"):
            self.assertNotEqual(node.text, "any")

    def test_cross_zone_matrix_matches_the_model(self):
        ports = sorted(set(topology.iter_ports(topology.FLOWS)) | {80, 3306, 8443, 9001})
        checked = 0
        for src in topology.HOSTS:
            for dst in topology.HOSTS:
                if src.zone.vlan_id == dst.zone.vlan_id:
                    continue
                iface = self.iface_by_vlan[src.zone.vlan_id]
                for port in ports:
                    want, why = topology.firewall_decision(src.ip, dst.ip, port, "tcp")
                    got = effective(self.rules, iface, "tcp", src.ip, dst.ip, port)
                    checked += 1
                    self.assertEqual(
                        want, "allow" if got == "pass" else "deny",
                        f"{src.name}({src.ip}) -> {dst.name}({dst.ip}:{port}) "
                        f"config={got} model={want} ({why})",
                    )
        self.assertGreater(checked, 100, "the matrix collapsed to nothing and proves nothing")

    def test_intra_zone_flows_are_not_policed_by_the_firewall(self):
        """Same-VLAN traffic is switched by sp-br-trunk and never reaches em1."""
        for flow in topology.FLOWS:
            dst = topology.HOST_BY_IP[flow.destination]
            for name in flow.sources:
                src = topology.HOST_BY_NAME[name]
                if src.zone.vlan_id != dst.zone.vlan_id:
                    continue
                iface = self.iface_by_vlan[src.zone.vlan_id]
                offenders = [r for r in self.rules
                             if r["iface"] == iface and r["type"] == "pass"
                             and r["proto"] == "tcp"
                             and r["dst"] is not None
                             and ipaddress.ip_address(dst.ip) in r["dst"]]
                self.assertEqual(offenders, [],
                                 f"{flow.description} is same-zone; a rule for it means "
                                 "the config assumes a routed path that does not exist")

    def test_no_rule_without_a_flow_behind_it(self):
        allowed_descrs = {f.description for f in topology.FLOWS}
        for r in self.rules:
            if r["type"] != "pass":
                continue
            if r["descr"].startswith("Management: "):
                continue  # pinned down by the management test below
            if r["proto"] == "icmp" and r["descr"].startswith("Zone "):
                continue  # documented same-zone gateway reachability
            self.assertTrue(
                any(r["descr"].startswith(a) for a in allowed_descrs),
                f"unexplained allow rule: {r['descr']}",
            )

    def test_management_path_is_restricted_to_the_dev_zone(self):
        dev = topology.ZONES[0]
        mgmt = [r for r in self.rules if r["descr"].startswith("Management: ")]
        self.assertEqual(
            sorted((r["type"], r["iface"], r["proto"], str(r["src"]), str(r["dst"]), r["dport"])
                   for r in mgmt),
            [("pass", self.iface_by_vlan[dev.vlan_id], "tcp", dev.subnet,
              f"{dev.gateway}/32", port) for port in (22, 443)])
        self.assertEqual(self.root.find("system/webgui").findtext("protocol"), "https")
        self.assertEqual(self.root.find("system/ssh").findtext("enable"), "enabled")

    def test_wan_is_a_static_address_on_the_fabric_segment(self):
        wan = self.root.find("interfaces").find("wan")
        self.assertEqual(wan.findtext("if"), self.gen.WAN_NIC)
        self.assertEqual(wan.findtext("ipaddr"), self.gen.WAN_IP)
        gw = self.root.find("gateways").find("gateway_item")
        self.assertEqual(gw.findtext("gateway"), self.gen.WAN_GW)
        self.assertEqual(gw.findtext("interface"), "wan")
        # sp-br-wan has no DHCP server, so a dhcp WAN would leave the installer
        # with no route and no way to fetch its packages.
        self.assertNotEqual(wan.findtext("ipaddr"), "dhcp")


if __name__ == "__main__":
    unittest.main()
