#!/usr/bin/env python3
"""Emit the pfSense config.xml that realises the SecurePipe inter-zone policy.

onprem/vlan-lab/topology.py is the single source of truth for the zones, hosts
and allowed flows; this script turns that model into a firewall configuration
rather than a hand-written one, so a change to the topology cannot silently
diverge from what the firewall enforces.

Naming. topology.ZONE.interface holds the Linux-side name ("vlan10"). pfSense
names an 802.1Q child <parent>.<tag>, so the same object is em1.10 here
because the LAN side of the VM is one trunk nic (em1) carrying tags 10/100/200.
The generator asserts the tag matches, so the two spellings stay linked.

Policy. pf drops whatever no rule passes, and this file replaces the factory
config, so its "allow LAN to any" rules do not exist here. The anti-lockout rule
is switched off too, which leaves management to the explicit rules below. Only
inter-zone traffic is ruled: two hosts in one VLAN are switched by sp-br-trunk at
layer 2 and never reach the guest.

Not yet validated against a running pfSense: there is no install media. Compare
with a config exported from the installed release before loading this one.

Usage: onprem/pfsense/gen-config.py [--out FILE]
Environment overrides (the WAN side of the fabric is addressed statically
because sp-br-wan has no DHCP server):
  SP_PFSENSE_WAN_IP=10.66.0.2  SP_PFSENSE_WAN_MASK=24  SP_PFSENSE_WAN_GW=10.66.0.1
  SP_PFSENSE_LAN_NIC=em1       SP_PFSENSE_WAN_NIC=em0  SP_PFSENSE_DNS=1.1.1.1
"""

from __future__ import annotations

import argparse
import ipaddress
import os
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "onprem" / "vlan-lab"))

import topology  # noqa: E402  (the lab model, not a third-party package)

WAN_IP = os.environ.get("SP_PFSENSE_WAN_IP", "10.66.0.2")
WAN_MASK = os.environ.get("SP_PFSENSE_WAN_MASK", "24")
WAN_GW = os.environ.get("SP_PFSENSE_WAN_GW", "10.66.0.1")
LAN_NIC = os.environ.get("SP_PFSENSE_LAN_NIC", "em1")
WAN_NIC = os.environ.get("SP_PFSENSE_WAN_NIC", "em0")
HOSTNAME = "securepipe-fw"
DOMAIN = "lab.local"


def zone_iface(index: int) -> str:
    """pfSense aliases: the first zone is lan, the rest are opt1, opt2, ..."""
    return "lan" if index == 0 else f"opt{index}"


def vlan_ifname(zone: topology.Zone) -> str:
    tag = zone.vlan_id
    assert zone.interface == f"vlan{tag}", f"unexpected interface name {zone.interface}"
    return f"{LAN_NIC}.{tag}"


def netmask(subnet: str) -> str:
    return str(ipaddress.ip_network(subnet).prefixlen)


def upstream_dns() -> list[str]:
    # Not read from /etc/resolv.conf: under WSL that is a resolver local to the
    # distro (10.255.255.254), which is no use to the guest.
    return [os.environ.get("SP_PFSENSE_DNS") or "1.1.1.1"]


def sub(parent: ET.Element, tag: str, text: str | None = None) -> ET.Element:
    node = ET.SubElement(parent, tag)
    if text is not None:
        node.text = text
    return node


def interface_node(parent: ET.Element, name: str, nic: str, ip: str, mask: str,
                   *, gateway: str | None = None) -> None:
    # blockpriv/blockbogons are presence flags in pfSense and are left out: the
    # WAN segment of this fabric is itself RFC1918.
    iface = sub(parent, name)
    sub(iface, "enable")
    sub(iface, "if", nic)
    sub(iface, "ipaddr", ip)
    sub(iface, "subnet", mask)
    if gateway:
        sub(iface, "gateway", gateway)


def build() -> ET.ElementTree:
    errors = topology.validate_topology()
    if errors:
        raise SystemExit("topology model is invalid: " + "; ".join(errors))

    pf = ET.Element("pfsense")

    system = sub(pf, "system")
    sub(system, "optimization", "normal")
    sub(system, "hostname", HOSTNAME)
    sub(system, "domain", DOMAIN)
    for dns in upstream_dns():
        sub(system, "dnsserver", dns)
    sub(system, "dnsallowoverride")
    sub(system, "timezone", "UTC")
    sub(system, "timezone_abbr", "GMT")
    sub(system, "language", "en")
    gui = sub(system, "webgui")
    sub(gui, "protocol", "https")
    sub(gui, "port", "443")
    sub(gui, "noantilockout")
    sub(gui, "ssl-certref", "")
    sub(gui, "authmode", "Local Database")
    ssh = sub(system, "ssh")
    sub(ssh, "enable", "enabled")
    sub(ssh, "port", "22")
    sub(system, "disablechecksumoffloading")
    sub(system, "allowForceDiscovery")

    interfaces = sub(pf, "interfaces")
    interface_node(interfaces, "wan", WAN_NIC, WAN_IP, WAN_MASK, gateway="V4WANGW")
    for index, zone in enumerate(topology.ZONES):
        interface_node(interfaces, zone_iface(index), vlan_ifname(zone),
                       zone.gateway, netmask(zone.subnet))
    # em1 itself needs no alias: pfSense brings up the parent nic when it creates
    # em1.{10,100,200}, and giving the trunk its own address would put the
    # untagged native VLAN on the routing table, which the fabric does not carry.

    vlans = sub(pf, "vlans")
    for zone in topology.ZONES:
        vlan = sub(vlans, "vlan")
        sub(vlan, "if", LAN_NIC)
        sub(vlan, "tag", str(zone.vlan_id))
        sub(vlan, "pcp")
        sub(vlan, "descr", zone.name)
        sub(vlan, "vlanif", vlan_ifname(zone))

    gateways = sub(pf, "gateways")
    gw = sub(gateways, "gateway_item")
    sub(gw, "interface", "wan")
    sub(gw, "name", "V4WANGW")
    sub(gw, "gateway", WAN_GW)
    sub(gw, "ipprotocol", "inet")
    sub(gw, "weight", "")
    sub(gw, "descr", "Upstream gateway on sp-br-wan")

    sub(pf, "staticroutes")
    nat = sub(pf, "nat")
    outbound = sub(nat, "outbound")
    # The zones are RFC1918 and have no route on the WSL side, so egress the
    # policy ever grants (the installer's package fetch) leaves NAT'd.
    sub(outbound, "mode", "automatic")

    sub(pf, "dhcpd")
    sub(pf, "dnssrv")
    sub(pf, "unbound")
    sub(pf, "captiveportal")

    filter_node = ET.Element("filter")
    sub(filter_node, "alias")
    # Anti-lockout is off, so management has to be ruled explicitly. Binding
    # it to the Dev zone is what the source document's segmentation asks for and
    # keeps the webGUI off the Prod Cloud zone.
    for port, label in ((443, "webConfigurator"), (22, "SSH")):
        rule(filter_node, "pass", zone_iface(0), "tcp", topology.ZONES[0].subnet,
             topology.ZONES[0].gateway, str(port),
             f"Management: {label} from the Dev zone only")
    for zone in topology.ZONES:
        # Same-zone gateway ICMP is what topology.firewall_decision allows; the
        # fabric proves the switched path, this makes the routed path match.
        rule(filter_node, "pass", zone_iface(topology.ZONES.index(zone)), "icmp",
             zone.subnet, zone.gateway, None,
             f"Zone {zone.name}: gateway reachable from inside its own VLAN")
    for flow in topology.FLOWS:
        dest = topology.HOST_BY_IP[flow.destination]
        for source_name in flow.sources:
            src = topology.HOST_BY_NAME[source_name]
            if src.zone.vlan_id == dest.zone.vlan_id:
                continue  # switched at layer 2, the firewall never sees it
            index = next(i for i, z in enumerate(topology.ZONES)
                         if z.vlan_id == src.zone.vlan_id)
            for port in flow.ports:
                rule(filter_node, "pass", zone_iface(index), flow.protocol,
                     f"{src.ip}/32", dest.ip, str(port),
                     f"{flow.description} (tcp/{port})")
    for index, zone in enumerate(topology.ZONES):
        rule(filter_node, "block", zone_iface(index), "all", "any", "any", None,
             f"Default deny into {zone.name}: no flow in the lab model")
    rule(filter_node, "block", "wan", "all", "any", "any", None,
         "Default deny from the outside segment")
    pf.append(filter_node)

    sub(pf, "installedpackages")
    sub(pf, "openvpn")
    jobs = sub(pf, "cron")
    sub(jobs, "job")

    ET.indent(pf)
    return ET.ElementTree(pf)


def endpoint(parent: ET.Element, tag: str, address: str, port: str | None = None) -> None:
    node = sub(parent, tag)
    if address == "any":
        sub(node, "any")  # the literal string "any" would be read as an alias name
    else:
        sub(node, "address", address)
    if port:
        sub(node, "port", port)


def rule(parent: ET.Element, kind: str, iface: str, proto: str, src: str,
         dst: str, dport: str | None, descr: str) -> None:
    node = sub(parent, "rule")
    sub(node, "type", kind)
    sub(node, "interface", iface)
    sub(node, "ipprotocol", "inet")
    if kind == "block":
        # Deny is the interesting event for the demo: the logs are the evidence
        # that a flow the model does not allow was stopped.
        sub(node, "log")
    if proto != "all":
        sub(node, "protocol", proto)
    endpoint(node, "source", src)
    endpoint(node, "destination", dst, dport)
    sub(node, "descr", descr)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--out", default=str(REPO / "onprem/pfsense/config.xml"))
    args = ap.parse_args()
    tree = build()
    body = ET.tostring(tree.getroot(), encoding="unicode")
    Path(args.out).write_text('<?xml version="1.0" encoding="utf-8"?>\n'
                              + body + "\n")
    passes = sum(1 for r in tree.getroot().find("filter").findall("rule")
                 if r.findtext("type") == "pass")
    blocks = sum(1 for r in tree.getroot().find("filter").findall("rule")
                 if r.findtext("type") == "block")
    print(f"wrote {args.out}: {passes} explicit allow rules, {blocks} default-deny rules")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
