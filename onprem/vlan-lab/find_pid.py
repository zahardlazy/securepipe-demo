#!/usr/bin/env python3
"""Resolve a Docker container ID to its host PID through cgroups."""

from __future__ import annotations

from pathlib import Path
import sys
import time


def find_pid(container_id: str) -> int | None:
    for cgroup_file in Path("/proc").glob("[0-9]*/cgroup"):
        try:
            if container_id in cgroup_file.read_text(errors="replace"):
                return int(cgroup_file.parent.name)
        except (FileNotFoundError, PermissionError, ProcessLookupError, ValueError):
            continue
    return None


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: find_pid.py CONTAINER_ID", file=sys.stderr)
        return 2
    container_id = sys.argv[1]
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        pid = find_pid(container_id)
        if pid is not None:
            print(pid)
            return 0
        time.sleep(0.25)
    print(f"container PID not found: {container_id[:12]}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
