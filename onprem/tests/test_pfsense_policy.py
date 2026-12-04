#!/usr/bin/env python3
"""Runtime proof: real TCP connects through the pfSense guest equal the model.

One network namespace per host in topology.py, on an access port of its VLAN and
with the pfSense zone address as default gateway. Every host listens on every
probed port, so a refused or timed-out connect can only be the firewall.
Needs root, the fabric and a running guest; skips otherwise.
"""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "onprem" / "vlan-lab"))
import topology  # noqa: E402

BRIDGE = "sp-br-trunk"
PORTS = sorted(set(topology.iter_ports(topology.FLOWS)) | {80, 3306, 8443, 9001})

LISTEN = """
import selectors, socket, sys
sel = selectors.DefaultSelector()
for p in map(int, sys.argv[1:]):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", p)); s.listen(128); sel.register(s, selectors.EVENT_READ)
while True:
    for key, _ in sel.select():
        key.fileobj.accept()[0].close()
"""
PROBE = """
import json, socket, sys
from concurrent.futures import ThreadPoolExecutor
def one(t):
    try:
        socket.create_connection(tuple(t), timeout=3).close(); return True
    except OSError:
        return False
targets = json.loads(sys.argv[1])
with ThreadPoolExecutor(16) as pool:
    print(json.dumps(list(pool.map(one, targets))))
"""


def run(*args, check=True):
    return subprocess.run(args, check=check, capture_output=True, text=True)


def main():
    if os.geteuid() != 0:
        print("SKIP: pfSense policy test needs root")
        return 0
    if run("pgrep", "-f", "^qemu-system-x86_64 -name securepipe-pfsense", check=False).returncode:
        print("SKIP: no pfSense guest is running")
        return 0
    if Path("/sys/class/net/sp-t-vault").exists():
        print("SKIP: lab services hold these addresses (pfsense/vlan-services.sh down first)")
        return 0
    listeners, made = [], []
    try:
        for i, host in enumerate(topology.HOSTS):
            ns, port, vlan = f"sp-pns-{i}", f"sp-p-{i}", str(host.zone.vlan_id)
            run("ip", "netns", "del", ns, check=False)
            run("ip", "link", "del", port, check=False)
            run("ip", "netns", "add", ns)
            made.append((ns, port))
            run("ip", "link", "add", port, "type", "veth", "peer", "name", "eth0",
                "netns", ns, "address", f"02:50:00:01:00:{i + 1:02x}")
            run("ip", "link", "set", port, "master", BRIDGE, "up")
            run("bridge", "vlan", "add", "dev", port, "vid", vlan, "pvid", "untagged")
            run("ip", "-n", ns, "link", "set", "lo", "up")
            run("ip", "-n", ns, "link", "set", "eth0", "up")
            run("ip", "-n", ns, "addr", "add", f"{host.ip}/24", "dev", "eth0")
            run("ip", "-n", ns, "route", "add", "default", "via", host.zone.gateway)
            # pfSense may still cache a previous holder of this address (the
            # attached service): talk to it first so it learns this MAC
            run("ip", "netns", "exec", ns, "ping", "-c1", "-W3", host.zone.gateway)
            listeners.append(subprocess.Popen(
                ["ip", "netns", "exec", ns, sys.executable, "-c", LISTEN, *map(str, PORTS)]))
        time.sleep(3)
        checked = allowed = 0
        wrong = []
        for i, src in enumerate(topology.HOSTS):
            targets = [(d, p) for d in topology.HOSTS
                       if d.zone.vlan_id != src.zone.vlan_id for p in PORTS]
            result = json.loads(run("ip", "netns", "exec", f"sp-pns-{i}", sys.executable, "-c",
                                    PROBE, json.dumps([(d.ip, p) for d, p in targets])).stdout)
            for (dst, port), connected in zip(targets, result):
                want = topology.firewall_decision(src.ip, dst.ip, port, "tcp")[0] == "allow"
                checked += 1
                allowed += connected
                if want != connected:
                    wrong.append(f"{src.name} -> {dst.name}:{port} connected={connected} model={want}")
        # management (webGUI, SSH) answers on the Dev gateway to the Dev zone only
        for i, src in enumerate(topology.HOSTS):
            targets = [(src.zone.gateway, p) for p in (443, 22)]
            result = json.loads(run("ip", "netns", "exec", f"sp-pns-{i}", sys.executable, "-c",
                                    PROBE, json.dumps(targets)).stdout)
            for (gateway, port), connected in zip(targets, result):
                if connected != (src.zone == topology.ZONES[0]):
                    wrong.append(f"{src.name} -> firewall {gateway}:{port} connected={connected}")
        for line in wrong[:20]:
            print("FAIL:", line)
        print(f"{checked} cross-zone probes, {allowed} connected, "
              f"{checked - allowed} blocked, {len(wrong)} disagree with the model")
        if wrong or not allowed:
            return 1
        print("PASS: pfSense enforces the lab model")
        return 0
    finally:
        for proc in listeners:
            proc.kill()
        for ns, port in made:
            run("ip", "link", "del", port, check=False)
            run("ip", "netns", "del", ns, check=False)


if __name__ == "__main__":
    raise SystemExit(main())
