#!/usr/bin/env python3
"""Measure the admission check: detection, false alarms and added delay.

Pushes one unsigned image to Harbor, then asks the cluster to create pods with
--dry-run=server: every request goes through Kyverno and nothing is started.
The image is deleted at the end.  The alert timer reports the denials as one
GitLab incident (pod measure-unsigned): close it after the run.  Run: python3 onprem/tests/measure_admission.py [rounds]
"""
import base64
import json
import os
import shutil
import ssl
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

HOME = Path.home()
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "portal"))
import lab_actions  # noqa: E402

UNSIGNED = f"harbor.lab.local/securepipe/measure-unsigned:{os.getpid()}"
BASELINE = "registry.k8s.io/pause:3.10"  # no policy covers this image outside the app namespace


def kubectl(*args, stdin=None):
    return subprocess.run(["kubectl", *args], input=stdin, text=True, capture_output=True)


def create(namespace, image, name):
    pod = {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": name, "namespace": namespace},
           "spec": {"containers": [{"name": "c", "image": image, "securityContext": {
               "runAsNonRoot": True, "allowPrivilegeEscalation": False,
               "capabilities": {"drop": ["ALL"]}, "seccompProfile": {"type": "RuntimeDefault"}}}]}}
    start = time.monotonic()
    result = kubectl("create", "--dry-run=server", "-f", "-", stdin=json.dumps(pod))
    return time.monotonic() - start, result.returncode == 0, result.stderr


def push_unsigned():
    config = Path(tempfile.mkdtemp(prefix="sp-measure-"))
    try:
        lab_actions._robot_config(config)
        subprocess.run(f"c=$(docker create alpine:3.20) && docker export $c | docker import - {UNSIGNED}; docker rm $c; "
                       f"docker --config {config} push {UNSIGNED}", shell=True, check=True, capture_output=True)
    finally:
        shutil.rmtree(config, ignore_errors=True)


def delete_unsigned():
    subprocess.run(["docker", "rmi", UNSIGNED], capture_output=True)
    password = (HOME / "secrets/harbor-admin-password").read_bytes().strip()
    request = urllib.request.Request("https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/measure-unsigned", method="DELETE",
                                     headers={"Authorization": "Basic " + base64.b64encode(b"admin:" + password).decode()})
    urllib.request.urlopen(request, context=ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem")), timeout=30)


def measure(cases, rounds, times, wrong):
    for i in range(rounds):  # interleaved, so a busy machine slows all three alike
        for case, (namespace, image, expected) in cases.items():
            seconds, allowed, err = create(namespace, image, f"measure-{case}")  # one name: one incident, not one per round
            times[case].append(seconds)
            if allowed != expected or (not expected and "no matching signatures found" not in err):
                wrong[case].append(err.strip()[:200])


def main():
    rounds = int(sys.argv[1]) if len(sys.argv) > 1 else 20
    signed = kubectl("-n", "securepipe-app", "get", "deploy", "securepipe-app",
                     "-o", "jsonpath={.spec.template.spec.containers[0].image}").stdout
    assert "@sha256:" in signed, "the app is not pinned by digest"
    cases = {"baseline": ("default", BASELINE, True),
             "signed": ("securepipe-app", signed, True),
             "unsigned": ("securepipe-app", UNSIGNED, False)}
    times, wrong = {c: [] for c in cases}, {c: [] for c in cases}
    push_unsigned()
    try:
        measure(cases, rounds, times, wrong)
    finally:
        delete_unsigned()
    for case in cases:
        print(f"{case:9} n={rounds} median={statistics.median(times[case]):.2f}s "
              f"max={max(times[case]):.2f}s wrong={len(wrong[case])}")
    print(f"unsigned denied: {rounds - len(wrong['unsigned'])}/{rounds}")
    print(f"signed denied by mistake: {len(wrong['signed'])}/{rounds}")
    print("added delay, signed (median): "
          f"{statistics.median(times['signed']) - statistics.median(times['baseline']):.2f}s")
    for case, errors in wrong.items():
        if errors:
            print(case, errors[0])
    return any(wrong.values())


if __name__ == "__main__":
    sys.exit(main())
