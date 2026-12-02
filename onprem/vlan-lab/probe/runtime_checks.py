#!/usr/bin/env python3
"""Live allow/deny checks executed inside each VLAN endpoint container."""

from __future__ import annotations

import argparse
import fcntl
import os
import socket
import struct
import sys


CASES = {
    "dev": {
        "ip": "192.168.1.50",
        "allow": [("192.168.10.10", 22), ("192.168.10.10", 443)],
        "deny": [
            ("192.168.10.10", 80),
            ("192.168.10.20", 8200),
            ("192.168.20.100", 6443),
        ],
    },
    "ci": {
        "ip": "192.168.10.15",
        "allow": [
            ("192.168.10.20", 8200),
            ("192.168.10.30", 8080),
            ("192.168.10.30", 9000),
            ("192.168.10.40", 443),
            ("192.168.10.40", 4443),
            ("192.168.20.100", 6443),
        ],
        "deny": [("192.168.1.50", 22)],
    },
    "prod": {
        "ip": "192.168.20.101",
        "allow": [("192.168.10.40", 443)],
        "deny": [
            ("192.168.10.10", 443),
            ("192.168.10.20", 8200),
            ("192.168.10.40", 4443),
            ("192.168.1.50", 443),
        ],
    },
}


def source_ip() -> str:
    for _, name in socket.if_nameindex():
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            packed = struct.pack("256s", name.encode()[:15])
            address = socket.inet_ntoa(fcntl.ioctl(sock.fileno(), 0x8915, packed)[20:24])
            if not address.startswith("127."):
                return address
        except OSError:
            continue
        finally:
            sock.close()
    raise RuntimeError("no non-loopback IPv4 address")


def tcp_probe(host: str, port: int, timeout: float = 1.5) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout) as conn:
            conn.settimeout(timeout)
            return b"SP-PROBE" in conn.recv(128)
    except OSError:
        return False


def checksum(data: bytes) -> int:
    if len(data) % 2:
        data += b"\0"
    total = sum(struct.unpack(f"!{len(data) // 2}H", data))
    total = (total >> 16) + (total & 0xFFFF)
    total += total >> 16
    return (~total) & 0xFFFF


def ping(host: str, timeout: float = 1.5) -> bool:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP) as sock:
            sock.settimeout(timeout)
            packet_id = os.getpid() & 0xFFFF
            header = struct.pack("!BBHHH", 8, 0, 0, packet_id, 1)
            payload = b"securepipe-vlan-probe"
            message = header + payload
            packet = struct.pack("!BBHHH", 8, 0, checksum(message), packet_id, 1) + payload
            sock.sendto(packet, (host, 0))
            while True:
                data, _ = sock.recvfrom(2048)
                if len(data) >= 28 and data[20:22] == b"\x00\x00":
                    return True
    except OSError:
        return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check-ip-only", action="store_true")
    args = parser.parse_args()
    hostname = socket.gethostname()
    if hostname not in CASES:
        print(f"unknown probe hostname: {hostname}", file=sys.stderr)
        return 2
    case = CASES[hostname]
    actual_ip = source_ip()
    if actual_ip != case["ip"]:
        print(f"FAIL source IP expected={case['ip']} actual={actual_ip}")
        return 1
    print(f"PASS {hostname} source IP {actual_ip}")
    if args.check_ip_only:
        return 0

    failures = 0
    gateway = {
        "dev": "192.168.1.1",
        "ci": "192.168.10.1",
        "prod": "192.168.20.1",
    }[hostname]
    if ping(gateway):
        print(f"PASS {hostname} gateway ICMP {gateway}")
    else:
        print(f"FAIL {hostname} gateway ICMP {gateway}")
        failures += 1

    for host, port in case["allow"]:
        if tcp_probe(host, port):
            print(f"PASS ALLOW {hostname} -> {host}:{port}")
        else:
            print(f"FAIL ALLOW {hostname} -> {host}:{port}")
            failures += 1
    for host, port in case["deny"]:
        if not tcp_probe(host, port, timeout=1.0):
            print(f"PASS DENY {hostname} -> {host}:{port}")
        else:
            print(f"FAIL DENY {hostname} -> {host}:{port}")
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
