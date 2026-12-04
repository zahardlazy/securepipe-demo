#!/usr/bin/env python3
"""Small deterministic TCP service used to prove VLAN routing and firewall rules."""

from __future__ import annotations

import argparse
import fcntl
import os
from pathlib import Path
import signal
import socket
import socketserver
import struct
import sys
import threading
import time


class ProbeHandler(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(1)
        try:
            self.request.recv(1024)
        except OSError:
            pass
        port = self.server.server_address[1]
        try:
            self.request.sendall(f"SP-PROBE {port} OK\n".encode())
        except OSError:
            pass


class ReusableTCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def ipv4_addresses() -> list[str]:
    addresses: list[str] = []
    for _, name in socket.if_nameindex():
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            packed = struct.pack("256s", name.encode()[:15])
            addresses.append(socket.inet_ntoa(fcntl.ioctl(sock.fileno(), 0x8915, packed)[20:24]))
        except OSError:
            continue
        finally:
            sock.close()
    return addresses


def health(expected_ip: str | None, ports: list[int]) -> int:
    addresses = ipv4_addresses()
    if expected_ip and expected_ip not in addresses:
        print(f"expected IP {expected_ip} not present; found {addresses}", file=sys.stderr)
        return 1
    for port in ports:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=1) as conn:
                if b"SP-PROBE" not in conn.recv(128):
                    return 1
        except OSError as exc:
            print(f"port {port} unhealthy: {exc}", file=sys.stderr)
            return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    serve = sub.add_parser("serve")
    serve.add_argument("--ports", default="")
    serve.add_argument("--idle", action="store_true")
    check = sub.add_parser("health")
    check.add_argument("--ports", default="")
    args = parser.parse_args()
    ports = [int(port) for port in args.ports.split(",") if port]
    expected_ip = os.environ.get("SP_EXPECTED_IP")

    if args.command == "health":
        return health(expected_ip, ports)

    servers: list[ReusableTCPServer] = []
    threads: list[threading.Thread] = []
    for port in ports:
        server = ReusableTCPServer(("0.0.0.0", port), ProbeHandler)
        servers.append(server)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        threads.append(thread)

    stop = threading.Event()

    def shutdown(_signum, _frame):
        stop.set()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    print(f"probe ready ports={ports} addresses={ipv4_addresses()}", flush=True)
    while not stop.wait(1):
        pass
    for server in servers:
        server.shutdown()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
