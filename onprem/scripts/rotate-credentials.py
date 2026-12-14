#!/usr/bin/env python3
"""Short-lived Harbor credential for CI, and a Kyverno key that follows Vault.

Run every 7.5 minutes by securepipe-rotate.timer.

Harbor robots can only expire after whole days, so two push/pull robots take
turns: each run gives the idle one a new secret and publishes it to
kv/data/ci/harbor, where the CI jobs read it. The previously published one keeps
working until the next run. A secret a job reads therefore dies within 15
minutes and still has at least 7.5 minutes left when read.

The same run reads the public half of Vault's transit key "cosign" and rewrites
the Kyverno policy if it differs.

  rotate-credentials.py bootstrap   one-off: Vault policy and renewable token
  rotate-credentials.py             rotate and reconcile
  rotate-credentials.py --all       renew both robots at once (after a leak)
"""
import base64, json, ssl, subprocess, sys, urllib.error, urllib.request
from pathlib import Path

HOME = Path.home()
SECRETS = HOME / "secrets"
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
HARBOR = "https://harbor.lab.local/api/v2.0"
VAULT = "https://vault.lab.local/v1"
TOKEN_FILE = SECRETS / "vault-rotator-token"
KV = "/kv/data/ci/harbor"
ROBOTS = ("ci-blue", "ci-green")
POLICY_NAME = "verify-securepipe-images"
KUBECTL = str(HOME / ".local/bin/kubectl")
POLICY = f'''
path "kv/data/ci/harbor" {{ capabilities = ["read", "create", "update"] }}
path "transit/keys/cosign" {{ capabilities = ["read"] }}
'''


def http(url, headers, method="GET", body=None):
    req = urllib.request.Request(url, method=method, headers={"Content-Type": "application/json", **headers},
                                 data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(req, context=CTX, timeout=20) as resp:
        text = resp.read()
    return json.loads(text) if text else None


def harbor(path, method="GET", body=None):
    password = (SECRETS / "harbor-admin-password").read_text().strip()
    auth = base64.b64encode(f"admin:{password}".encode()).decode()
    return http(HARBOR + path, {"Authorization": "Basic " + auth}, method, body)


def vault(path, method="GET", body=None, token_file=TOKEN_FILE):
    return http(VAULT + path, {"X-Vault-Token": token_file.read_text().strip()}, method, body)


def bootstrap():
    root = SECRETS / "vault-root-token"
    vault("/sys/policies/acl/credential-rotator", "PUT", {"policy": POLICY}, root)
    made = vault("/auth/token/create-orphan", "POST",
                 {"policies": ["credential-rotator"], "period": "720h", "no_default_policy": False,
                  "display_name": "credential-rotator"}, root)
    TOKEN_FILE.touch(mode=0o600)
    TOKEN_FILE.write_text(made["auth"]["client_token"])
    print(f"renewable token for policy credential-rotator written to {TOKEN_FILE}")


def robot(name):
    project = harbor("/projects/securepipe")["project_id"]
    found = harbor(f"/robots?q=Level%3Dproject%2CProjectID%3D{project}&page_size=100") or []
    for item in found:
        if item["name"].endswith("+" + name):
            secret = harbor(f"/robots/{item['id']}", "PATCH", {"secret": ""})["secret"]
            return item["name"], secret
    made = harbor("/robots", "POST", {
        "name": name, "description": "CI push/pull, secret rotated every 7.5 min", "duration": -1,
        "level": "project", "permissions": [{"kind": "project", "namespace": "securepipe", "access": [
            {"resource": "repository", "action": "pull"}, {"resource": "repository", "action": "push"}]}]})
    return made["name"], made["secret"]


def rotate():
    data = vault(KV)["data"]["data"]
    idle = ROBOTS[1] if data.get("robot_user", "").endswith("+" + ROBOTS[0]) else ROBOTS[0]
    user, secret = robot(idle)
    vault(KV, "POST", {"data": {**data, "robot_user": user, "robot_secret": secret}})
    print(f"published a fresh secret for {user}")


def with_key(policy, pem):
    """Return (policy, changed): every publicKeys entry set to pem."""
    changed = False

    def walk(node):
        nonlocal changed
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "publicKeys":
                    if value.strip() != pem.strip():
                        node[key], changed = pem.strip(), True
                else:
                    walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(policy["spec"])
    return policy, changed


def reconcile_key():
    info = vault("/transit/keys/cosign")["data"]
    pem = info["keys"][str(info["latest_version"])]["public_key"]
    live = json.loads(subprocess.run([KUBECTL, "get", "clusterpolicy", POLICY_NAME, "-o", "json"],
                                     check=True, capture_output=True, text=True).stdout)
    live, changed = with_key(live, pem)
    if not changed:
        print("Kyverno public key matches Vault")
        return
    patch = json.dumps({"spec": {"rules": live["spec"]["rules"]}})
    subprocess.run([KUBECTL, "patch", "clusterpolicy", POLICY_NAME, "--type=merge", "-p", patch],
                   check=True, capture_output=True, text=True)
    print("Kyverno public key differed from Vault: policy updated")


if __name__ == "__main__":
    if sys.argv[1:] == ["bootstrap"]:
        bootstrap()
    elif sys.argv[1:] == ["--all"]:   # incident: renew both robots now, so no secret read before this works
        vault("/auth/token/renew-self", "POST", {})
        for _ in ROBOTS:
            rotate()
        reconcile_key()
    else:
        vault("/auth/token/renew-self", "POST", {})
        rotate()
        reconcile_key()
