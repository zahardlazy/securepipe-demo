#!/usr/bin/env python3
"""Give securepipe-app its own pull-only Harbor credential.

Without it a node that does not hold the image yet gets 401 from the private
project. Creates (or rotates) a pull-only robot, stores it as a registry secret
and attaches that to the namespace's default ServiceAccount, so the manifest the
deploy job applies needs no change. Secrets travel on stdin and are never printed.
"""
import base64, json, ssl, subprocess, urllib.request
from pathlib import Path

HOME = Path.home()
BASE = "https://harbor.lab.local/api/v2.0"
NS, SECRET, ROBOT, DAYS = "securepipe-app", "harbor-pull", "app-pull", 90
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
AUTH = base64.b64encode(
    b"admin:" + (HOME / "secrets/harbor-admin-password").read_bytes().strip()).decode()


def api(method, path, body=None):
    req = urllib.request.Request(BASE + path, method=method,
                                 data=json.dumps(body).encode() if body else None)
    req.add_header("Authorization", "Basic " + AUTH)
    req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, context=CTX, timeout=20) as resp:
        text = resp.read()
        return json.loads(text) if text else None


def kubectl(*args, stdin=None):
    subprocess.run([str(HOME / ".local/bin/kubectl"), *args], input=stdin, text=True,
                   check=True, stdout=subprocess.DEVNULL)


project = api("GET", "/projects/securepipe")["project_id"]
for robot in api("GET", f"/robots?q=Level%3Dproject%2CProjectID%3D{project}&page_size=100") or []:
    if robot["name"].endswith("+" + ROBOT):
        api("DELETE", f"/robots/{robot['id']}")
made = api("POST", "/robots", {
    "name": ROBOT, "description": "pull-only, used by the securepipe-app namespace",
    "duration": DAYS, "level": "project",
    "permissions": [{"kind": "project", "namespace": "securepipe",
                     "access": [{"resource": "repository", "action": "pull"}]}]})
auth = base64.b64encode(f"{made['name']}:{made['secret']}".encode()).decode()
config = {"auths": {"harbor.lab.local": {"username": made["name"],
                                          "password": made["secret"], "auth": auth}}}
kubectl("apply", "-f", "-", stdin=json.dumps({
    "apiVersion": "v1", "kind": "Secret", "metadata": {"name": SECRET, "namespace": NS},
    "type": "kubernetes.io/dockerconfigjson",
    "data": {".dockerconfigjson": base64.b64encode(json.dumps(config).encode()).decode()}}))
kubectl("-n", NS, "patch", "serviceaccount", "default", "-p",
        json.dumps({"imagePullSecrets": [{"name": SECRET}]}))
print(f"{made['name']}: pull-only, expires in {DAYS} days; secret {NS}/{SECRET} on the default ServiceAccount")
