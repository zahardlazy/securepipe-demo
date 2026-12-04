#!/usr/bin/env python3
"""Create least-privilege read-only credentials for the Flow Monitor and write onprem/dashboard/.env (0600).

Idempotent: re-running revokes/replaces the previous dashboard credentials. Secrets are never printed.
Admin material (root PAT, Harbor admin, Vault root, CI Dojo token) is used only here, never by the collector.
"""
import base64
import json
import os
import secrets
import ssl
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

HOME = Path.home()
DASH = Path(__file__).resolve().parent.parent
SECRETS = HOME / "secrets"
CA = HOME / ".local/share/mkcert/rootCA.pem"
GITLAB = "https://gitlab.lab.local"
HARBOR = "https://harbor.lab.local"
VAULT = "https://vault.lab.local"
DOJO = "https://defectdojo.lab.local"
K8S_API = "https://127.0.0.1:36443"
K3D = "k3d-securepipe-server-0"
NAME = "dashboard-ro"

CTX = ssl.create_default_context(cafile=str(CA))


def read_secret(name):
    return (SECRETS / name).read_text().strip()


def http(method, url, headers=None, body=None, ctx=CTX):
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = json.dumps(body).encode()
        hdrs["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
    try:
        with urllib.request.urlopen(req, context=ctx, timeout=30) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw.strip() else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, raw[:300].decode(errors="replace")


def basic(user, pw):
    return "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()


def step(msg):
    print(f"== {msg} ==", flush=True)


def gitlab_pat():
    step("GitLab: root PAT 'dashboard-ro' scope read_api (via gitlab-rails runner)")
    ruby = (DASH / "setup" / "gitlab_pat.rb").read_text()
    subprocess.run(["docker", "exec", "-i", "gitlab", "sh", "-c", "cat > /tmp/dash-pat.rb"],
                   input=ruby.encode(), check=True, stdin=None)
    out = subprocess.run(["docker", "exec", "gitlab", "gitlab-rails", "runner", "/tmp/dash-pat.rb"],
                         capture_output=True, text=True, stdin=subprocess.DEVNULL)
    print(out.stdout.strip())
    if out.returncode != 0:
        print(out.stderr[-800:])
        sys.exit("GitLab PAT creation failed")
    tok = subprocess.run(["docker", "exec", "gitlab", "cat", "/tmp/dash-pat"], capture_output=True,
                         text=True, check=True, stdin=subprocess.DEVNULL).stdout.strip()
    subprocess.run(["docker", "exec", "gitlab", "rm", "-f", "/tmp/dash-pat", "/tmp/dash-pat.rb"],
                   check=True, stdin=subprocess.DEVNULL)
    s, d = http("GET", f"{GITLAB}/api/v4/personal_access_tokens/self", {"PRIVATE-TOKEN": tok})
    print(f"  self: HTTP {s} name={d.get('name')} scopes={d.get('scopes')} expires_at={d.get('expires_at')}")
    s, _ = http("POST", f"{GITLAB}/api/v4/projects/1/issues", {"PRIVATE-TOKEN": tok}, {"title": "should-fail"})
    print(f"  negative test POST issue: HTTP {s} (expect 403)")
    if s != 403:
        sys.exit("GitLab token is not read-only")
    return tok


def harbor_robot():
    step("Harbor: project robot 'dashboard-ro' (list/read only)")
    auth = {"Authorization": basic("admin", read_secret("harbor-admin-password"))}
    s, proj = http("GET", f"{HARBOR}/api/v2.0/projects/securepipe", auth)
    pid = proj["project_id"]
    s, robots = http("GET", f"{HARBOR}/api/v2.0/robots?page_size=100&q=Level%3Dproject%2CProjectID%3D{pid}", auth)
    for r in robots if isinstance(robots, list) else []:
        if r["name"].endswith("+" + NAME):
            ds, _ = http("DELETE", f"{HARBOR}/api/v2.0/robots/{r['id']}", auth)
            print(f"  old robot {r['name']} deleted: HTTP {ds}")
    access = [{"resource": res, "action": act} for res, act in [
        ("repository", "list"), ("repository", "read"), ("repository", "pull"), ("artifact", "list"),
        ("artifact", "read"), ("tag", "list"), ("accessory", "list"), ("scan", "read")]]
    body = {"name": NAME, "level": "project", "duration": 90,
            "description": "SecurePipe Flow Monitor (read-only)",
            "permissions": [{"kind": "project", "namespace": "securepipe", "access": access}]}
    s, d = http("POST", f"{HARBOR}/api/v2.0/robots", auth, body)
    if s != 201:
        sys.exit(f"Harbor robot creation failed: HTTP {s} {d}")
    user, secret = d["name"], d["secret"]
    print(f"  created: HTTP {s} name={user} expires_at={d.get('expires_at')}")
    rauth = {"Authorization": basic(user, secret)}
    s, arts = http("GET", f"{HARBOR}/api/v2.0/projects/securepipe/repositories/app/artifacts?page_size=1", rauth)
    print(f"  read test list artifacts: HTTP {s} items={len(arts) if isinstance(arts, list) else arts}")
    s, _ = http("GET", f"{HARBOR}/api/v2.0/projects/securepipe/repositories/app", rauth)
    print(f"  read test get repository: HTTP {s}")
    if isinstance(arts, list) and arts:
        s, _ = http("GET", f"{HARBOR}/v2/securepipe/app/referrers/{arts[0]['digest']}", rauth)
        print(f"  read test OCI referrers: HTTP {s}")
    s, _ = http("DELETE", f"{HARBOR}/api/v2.0/projects/securepipe/repositories/app/artifacts/does-not-matter", rauth)
    print(f"  negative test DELETE artifact: HTTP {s} (expect 403)")
    if s != 403:
        sys.exit("Harbor robot is not read-only")
    return user, secret


def vault_token(env_old):
    step("Vault: policy 'dashboard-ro' (read transit/keys/cosign) + periodic token")
    root = {"X-Vault-Token": read_secret("vault-root-token")}
    policy = (DASH / "setup" / "vault-dashboard-ro.hcl").read_text()
    s, _ = http("PUT", f"{VAULT}/v1/sys/policies/acl/{NAME}", root, {"policy": policy})
    print(f"  policy write: HTTP {s} (expect 204)")
    s, lst = http("LIST", f"{VAULT}/v1/auth/token/accessors", root)
    for acc in (lst or {}).get("data", {}).get("keys", []):
        ls, info = http("POST", f"{VAULT}/v1/auth/token/lookup-accessor", root, {"accessor": acc})
        if ls == 200 and info["data"].get("display_name") == f"token-{NAME}":
            rs, _ = http("POST", f"{VAULT}/v1/auth/token/revoke-accessor", root, {"accessor": acc})
            print(f"  previous dashboard-ro token revoked: HTTP {rs}")
    s, d = http("POST", f"{VAULT}/v1/auth/token/create", root,
                {"policies": [NAME], "period": "768h", "display_name": NAME, "renewable": True})
    if s != 200:
        sys.exit(f"Vault token create failed: HTTP {s} {d}")
    tok, acc = d["auth"]["client_token"], d["auth"]["accessor"]
    print(f"  token created: policies={d['auth']['policies']} period=768h renewable={d['auth']['renewable']}")
    s, k = http("GET", f"{VAULT}/v1/transit/keys/cosign", {"X-Vault-Token": tok})
    print(f"  read test transit/keys/cosign: HTTP {s} type={(k or {}).get('data', {}).get('type')}")
    s, _ = http("POST", f"{VAULT}/v1/transit/sign/cosign", {"X-Vault-Token": tok}, {"input": "dGVzdA=="})
    print(f"  negative test transit/sign: HTTP {s} (expect 403)")
    s2, _ = http("GET", f"{VAULT}/v1/kv/data/ci/harbor", {"X-Vault-Token": tok})
    print(f"  negative test read kv/ci/harbor: HTTP {s2} (expect 403)")
    if s != 403 or s2 != 403:
        sys.exit("Vault token is not least-privilege")
    return tok, acc


def dojo_reader():
    step("DefectDojo: plain (non-superuser, non-staff) user 'dashboard-ro'")
    s, kv = http("GET", f"{VAULT}/v1/kv/data/ci/defectdojo", {"X-Vault-Token": read_secret("vault-root-token")})
    admin = {"Authorization": "Token " + kv["data"]["data"]["api_token"]}
    s, ref = http("GET", f"{DOJO}/api/v2/findings/?limit=1", admin)
    admin_count = ref["count"]
    s, users = http("GET", f"{DOJO}/api/v2/users/?username={NAME}", admin)
    for u in users.get("results", []):
        ds, _ = http("DELETE", f"{DOJO}/api/v2/users/{u['id']}/", admin)
        print(f"  old user id={u['id']} deleted: HTTP {ds}")
    pw = secrets.token_urlsafe(24) + "aA1!"
    s, u = http("POST", f"{DOJO}/api/v2/users/", admin,
                {"username": NAME, "email": f"{NAME}@lab.local", "password": pw, "is_active": True,
                 "is_superuser": False, "is_staff": False})
    if s != 201:
        sys.exit(f"Dojo user create failed: HTTP {s} {u}")
    print(f"  user id={u['id']} created (no roles API in this Dojo build)")
    pwfile = SECRETS / "defectdojo-dashboard-password"
    pwfile.write_text(pw)
    pwfile.chmod(0o600)
    s, t = http("POST", f"{DOJO}/api/v2/api-token-auth/", None, {"username": NAME, "password": pw})
    if s != 200:
        sys.exit(f"Dojo token fetch failed: HTTP {s} {t}")
    tok = t["token"]
    s, f = http("GET", f"{DOJO}/api/v2/findings/?limit=1", {"Authorization": "Token " + tok})
    print(f"  read test findings: HTTP {s} count={(f or {}).get('count')} (admin sees {admin_count})")
    if (f or {}).get("count") != admin_count:
        print("  plain user cannot see the engagement findings -> NOT usable; user deleted")
        http("DELETE", f"{DOJO}/api/v2/users/{u['id']}/", admin)
        pwfile.unlink()
        return None
    s, _ = http("POST", f"{DOJO}/api/v2/products/", {"Authorization": "Token " + tok},
                {"name": "should-fail", "description": "x", "prod_type": 1})
    print(f"  negative test POST product: HTTP {s} (expect 403)")
    if s != 403:
        sys.exit("Dojo token is not read-only")
    return tok


def k8s_sa():
    step("K8s: SA securepipe-dashboard/dashboard-ro + ClusterRole without secrets")
    manifest = (DASH / "setup" / "k8s-dashboard-ro.yaml").read_bytes()
    out = subprocess.run(["docker", "exec", "-i", K3D, "kubectl", "apply", "-f", "-"],
                         input=manifest, capture_output=True)
    print("  " + out.stdout.decode().strip().replace("\n", "\n  "))
    if out.returncode != 0:
        sys.exit(out.stderr.decode())
    kc = ["docker", "exec", K3D, "kubectl"]
    tok_b64 = ""
    for _ in range(20):
        tok_b64 = subprocess.run(kc + ["-n", "securepipe-dashboard", "get", "secret", "dashboard-ro-token",
                                       "-o", "jsonpath={.data.token}"], capture_output=True, text=True,
                                 stdin=subprocess.DEVNULL).stdout.strip()
        if tok_b64:
            break
        subprocess.run(["sleep", "1"])
    tok = base64.b64decode(tok_b64).decode()
    sa = "system:serviceaccount:securepipe-dashboard:dashboard-ro"
    for verb, res in [("list", "pods"), ("list", "policyreports.wgpolicyk8s.io"), ("list", "secrets"),
                      ("create", "pods"), ("delete", "deployments")]:
        r = subprocess.run(kc + ["auth", "can-i", verb, res, "-A", f"--as={sa}"], capture_output=True,
                           text=True, stdin=subprocess.DEVNULL).stdout.strip()
        print(f"  can-i {verb} {res}: {r}")
        if res in ("secrets",) or verb in ("create", "delete"):
            if r != "no":
                sys.exit("K8s SA is not least-privilege")
    kubeconf = (HOME / ".kube/config").read_text()
    ca_b64 = [l.split(":", 1)[1].strip() for l in kubeconf.splitlines() if "certificate-authority-data" in l][0]
    sec = DASH / ".secrets"
    sec.mkdir(mode=0o700, exist_ok=True)
    (sec / "k8s-ca.pem").write_bytes(base64.b64decode(ca_b64))
    k8s_ctx = ssl.create_default_context(cafile=str(sec / "k8s-ca.pem"))
    s, d = http("GET", f"{K8S_API}/api/v1/namespaces/securepipe-app/pods", {"Authorization": "Bearer " + tok},
                ctx=k8s_ctx)
    print(f"  read test from WSL host via {K8S_API}: HTTP {s} pods={len((d or {}).get('items', []))}")
    return tok


def load_env(path):
    env = {}
    if path.exists():
        for line in path.read_text().splitlines():
            if "=" in line and not line.startswith("#"):
                k, v = line.split("=", 1)
                env[k] = v
    return env


def main():
    env_path = DASH / ".env"
    old = load_env(env_path)
    dj = dojo_reader()
    gl = gitlab_pat()
    hu, hs = harbor_robot()
    vt, va = vault_token(old)
    kt = k8s_sa()
    lines = [
        "# generated by setup/setup_credentials.py - read-only credentials, never commit",
        "BIND=127.0.0.1", "PORT=18092", f"CA_FILE={CA}",
        f"GITLAB_URL={GITLAB}", "GITLAB_PROJECT_ID=1", f"GITLAB_TOKEN={gl}",
        f"HARBOR_URL={HARBOR}", "HARBOR_PROJECT=securepipe", "HARBOR_REPO=app",
        f"HARBOR_USER={hu}", f"HARBOR_SECRET={hs}",
        f"VAULT_URL={VAULT}", f"VAULT_TOKEN={vt}", f"VAULT_TOKEN_ACCESSOR={va}", "VAULT_TRANSIT_KEY=cosign",
        f"DOJO_URL={DOJO}", f"DOJO_TOKEN={dj or ''}", "DOJO_ENGAGEMENT_ID=1",
        f"K8S_API={K8S_API}", f"K8S_TOKEN={kt}", f"K8S_CA_FILE={DASH / '.secrets' / 'k8s-ca.pem'}",
        "DOCKER_SOCK=/var/run/docker.sock",
    ]
    tmp = env_path.with_suffix(".tmp")
    tmp.write_text("\n".join(lines) + "\n")
    tmp.chmod(0o600)
    tmp.replace(env_path)
    step("done")
    print(f"  wrote {env_path} (mode {oct(env_path.stat().st_mode & 0o777)}) keys: "
          + ", ".join(l.split('=')[0] for l in lines if '=' in l and not l.startswith('#')))


if __name__ == "__main__":
    main()
