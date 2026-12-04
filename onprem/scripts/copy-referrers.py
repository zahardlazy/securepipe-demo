#!/usr/bin/env python3
"""Copy the OCI referrers (Sigstore bundles: signature, SBOM, provenance) of one
image from the lab Harbor to an ECR repository. "cosign copy" leaves them behind.

  copy-referrers.py <digest> <ecr-registry> <ecr-repository> < ecr-password
"""
import base64, hashlib, json, ssl, sys, urllib.parse, urllib.request
from pathlib import Path

HOME = Path.home()
SRC_HOST, SRC_REPO = "harbor.lab.local", "securepipe/app"
digest, dst_host, dst_repo = sys.argv[1:4]


def basic(user, password):
    return "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()


SRC_AUTH = basic("robot$securepipe+ci",
                 (HOME / "secrets/harbor-robot-securepipe-ci.secret").read_text().strip())
DST_AUTH = basic("AWS", sys.stdin.read().strip())
LAB = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))


def call(url, auth, method="GET", data=None, headers=None, context=None):
    req = urllib.request.Request(url, method=method, data=data, headers=headers or {})
    req.add_unredirected_header("Authorization", auth)  # never follow a blob redirect with it
    return urllib.request.urlopen(req, context=context, timeout=60)


def src(path, accept="*/*"):
    return call(f"https://{SRC_HOST}/v2/{SRC_REPO}/{path}", SRC_AUTH,
                headers={"Accept": accept}, context=LAB)


def push_blob(blob):
    base = f"https://{dst_host}/v2/{dst_repo}"
    try:
        call(f"{base}/blobs/{blob}", DST_AUTH, "HEAD")
        return
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
    data = src(f"blobs/{blob}").read()
    assert "sha256:" + hashlib.sha256(data).hexdigest() == blob, "blob digest mismatch"
    location = call(f"{base}/blobs/uploads/", DST_AUTH, "POST", b"").headers["Location"]
    location = urllib.parse.urljoin(f"https://{dst_host}/", location)
    location += ("&" if "?" in location else "?") + "digest=" + blob
    call(location, DST_AUTH, "PUT", data, {"Content-Type": "application/octet-stream"})


index = json.load(src(f"referrers/{digest}", "application/vnd.oci.image.index.v1+json"))
for entry in index["manifests"]:
    resp = src(f"manifests/{entry['digest']}", entry["mediaType"])
    body = resp.read()
    manifest = json.loads(body)
    for blob in [manifest["config"], *manifest["layers"]]:
        push_blob(blob["digest"])
    call(f"https://{dst_host}/v2/{dst_repo}/manifests/{entry['digest']}", DST_AUTH, "PUT",
         body, {"Content-Type": entry["mediaType"]})
    print("copied", entry.get("artifactType", entry["mediaType"]), entry["digest"][:19])
print(f"{len(index['manifests'])} referrers copied")
