#!/usr/bin/env python3
"""Live check of rotate-credentials.py: a CI Harbor secret dies two rotations
after publication, and a drifted Kyverno public key is put back from Vault."""
import base64, importlib.util, json, subprocess, sys, urllib.error
from pathlib import Path

spec = importlib.util.spec_from_file_location("rot", Path(__file__).parent.parent / "scripts/rotate-credentials.py")
rot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rot)

if not rot.TOKEN_FILE.exists():
    print("SKIP: rotation is not bootstrapped (rotate-credentials.py bootstrap)")
    sys.exit(0)

failed = False


def check(ok, text):
    global failed
    failed |= not ok
    print(("PASS: " if ok else "FAIL: ") + text)


def published():
    data = rot.vault(rot.KV)["data"]["data"]
    return data["robot_user"], data["robot_secret"]


def grants(credential):
    """Actions Harbor grants this credential on the app repository ([] if refused)."""
    auth = base64.b64encode(":".join(credential).encode()).decode()
    url = rot.HARBOR.replace("/api/v2.0", "/service/token") + \
        "?service=harbor-registry&scope=repository:securepipe/securepipe-app:pull,push"
    try:
        token = rot.http(url, {"Authorization": "Basic " + auth})["token"]
    except urllib.error.HTTPError as error:
        if error.code == 401:
            return []
        raise
    claims = token.split(".")[1]
    access = json.loads(base64.urlsafe_b64decode(claims + "=" * (-len(claims) % 4)))["access"]
    return sorted(a for entry in access for a in entry["actions"])


rot.rotate()
first = published()
check(grants(first) == ["pull", "push"], f"fresh secret of {first[0]} may pull and push")
rot.rotate()
second = published()
check(second[0] != first[0], "the next rotation publishes the other robot")
check(grants(first) == ["pull", "push"], "the previous secret still works for one interval")
rot.rotate()
check(grants(first) == [], "two rotations after publication the secret is refused")
check(grants(published()) == ["pull", "push"], "the currently published secret works")


def live_keys():
    out = subprocess.run([rot.KUBECTL, "get", "clusterpolicy", rot.POLICY_NAME, "-o", "json"],
                         check=True, capture_output=True, text=True).stdout
    found = []
    rot_policy = json.loads(out)

    def walk(node):
        if isinstance(node, dict):
            for key, value in node.items():
                found.append(value.strip()) if key == "publicKeys" else walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(rot_policy["spec"])
    return rot_policy, found


policy, good = live_keys()
check(bool(good), f"policy pins {len(good)} public key entries")
wrong = subprocess.run("openssl ecparam -name prime256v1 -genkey -noout | openssl ec -pubout",
                       shell=True, check=True, capture_output=True, text=True).stdout
try:
    drifted, _ = rot.with_key(policy, wrong)
    subprocess.run([rot.KUBECTL, "patch", "clusterpolicy", rot.POLICY_NAME, "--type=merge", "-p",
                    json.dumps({"spec": {"rules": drifted["spec"]["rules"]}})], check=True, capture_output=True)
    check(live_keys()[1] != good, "drift injected")
finally:
    rot.reconcile_key()
check(live_keys()[1] == good, "reconcile restored the key that Vault holds")
sys.exit(1 if failed else 0)
