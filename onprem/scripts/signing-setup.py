#!/usr/bin/env python3
"""Commit signing for the lab: keys, developer clone and the pipeline's trust list.

Idempotent. Private keys stay in ~/secrets; only public keys reach GitLab, as
the file variable ALLOWED_SIGNERS that the commit-signature job trusts.

  signing-setup.py                     keys, dev1 clone, ALLOWED_SIGNERS
  signing-setup.py baseline <commit>   commits after <commit> must be signed
"""
import json, ssl, subprocess, sys, urllib.error, urllib.parse, urllib.request
from pathlib import Path

HOME = Path.home()
SECRETS = HOME / "secrets"
API = "https://gitlab.lab.local/api/v4"
PROJECT = "/projects/securepipe%2Fsecurepipe-demo"
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
SIGNERS = {"dev1@lab.local": "dev1-signing", "maintainer@lab.local": "lab-signing"}


def api(path, method="GET", body=None):
    req = urllib.request.Request(API + path, method=method,
                                 headers={"PRIVATE-TOKEN": (SECRETS / "gitlab-pat").read_text().strip(),
                                          "Content-Type": "application/json"},
                                 data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        text = resp.read()
    return json.loads(text) if text else None


def variable(key, value, kind="env_var"):
    body = {"key": key, "value": value, "variable_type": kind, "protected": False, "raw": True}
    try:
        api(f"{PROJECT}/variables/{key}", "PUT", body)
    except urllib.error.HTTPError as err:
        if err.code != 404:
            raise
        api(f"{PROJECT}/variables", "POST", body)


if sys.argv[1:2] == ["baseline"]:
    variable("SIGNING_BASELINE", sys.argv[2])
    print("SIGNING_BASELINE =", sys.argv[2])
    sys.exit()

lines = []
for principal, name in SIGNERS.items():
    key = SECRETS / name
    if not key.exists():
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", principal, "-f", str(key)], check=True)
    lines.append(f"{principal} {key.with_suffix('.pub').read_text().strip()}")
variable("ALLOWED_SIGNERS", "\n".join(lines) + "\n", "file")

clone = HOME / "dev1/securepipe-demo"
if clone.is_dir():
    for name, value in (("gpg.format", "ssh"), ("user.signingkey", str(SECRETS / "dev1-signing")), ("commit.gpgsign", "true")):
        subprocess.run(["git", "-C", str(clone), "config", name, value], check=True)
    print("dev1 clone signs every commit")
print(f"ALLOWED_SIGNERS holds {len(lines)} public keys")
