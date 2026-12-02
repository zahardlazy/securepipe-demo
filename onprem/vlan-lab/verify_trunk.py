#!/usr/bin/env python3
"""Prove that each access VLAN reaches the OPNsense TAP as an 802.1Q trunk."""

from __future__ import annotations

import os
import subprocess
import sys
import time


def main() -> int:
    entries = os.environ.get("SP_ENDPOINTS", "").split(",")
    selected = {}
    for entry in entries:
        if not entry:
            continue
        name, container_id, vlan, _address, gateway = entry.split(":", 4)
        if name in {"dev", "ci", "prod"}:
            selected[name] = (container_id, int(vlan), gateway)
    if set(selected) != {"dev", "ci", "prod"}:
        print("missing dev/ci/prod endpoint metadata", file=sys.stderr)
        return 1

    failures = 0
    for name in ("dev", "ci", "prod"):
        container_id, vlan, gateway = selected[name]
        pid = subprocess.check_output(
            ["python3", "/lab/find_pid.py", container_id], text=True
        ).strip()
        capture = subprocess.Popen(
            ["tcpdump", "-ni", "sp-tap-lan", "-e", "-l", "-c", "2", "icmp"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        time.sleep(0.3)
        ping = subprocess.run(
            ["nsenter", "--target", pid, "--net", "ping", "-c", "1", "-W", "1", gateway],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            stdout, stderr = capture.communicate(timeout=4)
        except subprocess.TimeoutExpired:
            capture.kill()
            stdout, stderr = capture.communicate()
        if ping.returncode == 0 and f"vlan {vlan}," in stdout:
            print(f"PASS trunk capture {name}: 802.1Q VLAN {vlan} -> {gateway}")
        else:
            print(
                f"FAIL trunk capture {name}: vlan={vlan} gateway={gateway} "
                f"ping_rc={ping.returncode} capture={stdout.strip()} {stderr.strip()}",
                file=sys.stderr,
            )
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
