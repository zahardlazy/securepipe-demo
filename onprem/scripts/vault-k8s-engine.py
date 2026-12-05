#!/usr/bin/env python3
"""Vault Kubernetes secrets engine: a fresh 15-minute deploy token per CI job.

Idempotent one-off setup (uses the Vault root token from ~/secrets, prints no
secret):  onprem/scripts/vault-k8s-engine.py
"""
import base64, json, ssl, subprocess, time, urllib.error, urllib.request
from pathlib import Path

HOME = Path.home()
REPO = Path(__file__).resolve().parents[2]
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
VAULT = "https://vault.lab.local/v1"
KUBECTL = str(HOME / ".local/bin/kubectl")
SERVER = "https://k3d-securepipe-serverlb:6443"


def vault(path, method="GET", body=None):
    token = (HOME / "secrets/vault-root-token").read_text().strip()
    req = urllib.request.Request(VAULT + path, method=method,
                                 headers={"X-Vault-Token": token, "Content-Type": "application/json"},
                                 data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        text = resp.read()
    return json.loads(text) if text else None


def kubectl(*args):
    return subprocess.run([KUBECTL, *args], check=True, capture_output=True, text=True).stdout


kubectl("create", "namespace", "securepipe-app", "--dry-run=client", "-o", "name")
kubectl("apply", "-f", str(REPO / "onprem/k8s/vault-deployer/rbac.yaml"))
for _ in range(30):
    data = json.loads(kubectl("-n", "vault-integration", "get", "secret", "vault-token-issuer", "-o", "json")).get("data", {})
    if "token" in data:
        break
    time.sleep(1)
ca = base64.b64decode(data["ca.crt"]).decode()
issuer = base64.b64decode(data["token"]).decode()

if "kubernetes/" not in vault("/sys/mounts")["data"]:
    vault("/sys/mounts/kubernetes", "POST", {"type": "kubernetes"})
vault("/kubernetes/config", "POST", {"kubernetes_host": SERVER, "kubernetes_ca_cert": ca,
                                     "service_account_jwt": issuer, "disable_local_ca_jwt": True})
vault("/kubernetes/roles/ci-deployer", "POST", {
    "allowed_kubernetes_namespaces": ["securepipe-app"], "service_account_name": "ci-deployer",
    "token_default_ttl": "15m", "token_max_ttl": "15m"})
# the cluster address and CA are public; only the token is secret and it is minted per job
vault("/kv/data/ci/cluster", "POST", {"data": {"server": SERVER, "ca": ca}})
vault("/sys/policies/acl/gitlab-ci", "PUT", {"policy": (REPO / "onprem/vault/policy/gitlab-ci.hcl").read_text()})
print("kubernetes secrets engine ready: role ci-deployer, TTL 15m, namespace securepipe-app")
