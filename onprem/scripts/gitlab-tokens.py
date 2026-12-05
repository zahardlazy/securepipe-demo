#!/usr/bin/env python3
"""Renew the lab's GitLab access tokens (root, dev1, reviewer1) before a demo.

Needs a still-valid root token in ~/secrets/gitlab-pat. Writes the new values
to ~/secrets (mode 600) and prints only expiry dates.
"""
import datetime, json, os, ssl, urllib.parse, urllib.request
from pathlib import Path

HOME = Path.home()
SECRETS = HOME / "secrets"
API = "https://gitlab.lab.local/api/v4"
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
EXPIRES = (datetime.date.today() + datetime.timedelta(days=180)).isoformat()


def api(path, method="GET", body=None):
    req = urllib.request.Request(API + path, method=method,
                                 headers={"PRIVATE-TOKEN": (SECRETS / "gitlab-pat").read_text().strip(),
                                          "Content-Type": "application/json"},
                                 data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        return json.loads(resp.read())


def store(name, value):
    path = SECRETS / name
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as fh:
        fh.write(value)


made = api("/personal_access_tokens/self/rotate", "POST", {"expires_at": EXPIRES})
store("gitlab-pat", made["token"])
print("root token renewed until", made["expires_at"])
for user in ("dev1", "reviewer1"):
    uid = api("/users?username=" + user)[0]["id"]
    made = api(f"/users/{uid}/personal_access_tokens", "POST",
               {"name": "lab-" + EXPIRES, "scopes": ["api", "write_repository"], "expires_at": EXPIRES})
    store(f"gitlab-{user}-pat", made["token"])
    print(user, "token renewed until", made["expires_at"])
    if user == "dev1":
        cred = HOME / ".dev1-cred"
        if cred.exists():
            line = f"https://dev1:{urllib.parse.quote(made['token'], safe='')}@gitlab.lab.local\n"
            with os.fdopen(os.open(cred, os.O_WRONLY | os.O_TRUNC, 0o600), "w") as fh:
                fh.write(line)
            print("dev1 clone credential updated")
