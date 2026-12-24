"""Parser checks for the Audit and Alerts pages. Run: .venv/bin/python -m backend.test_audit"""
import json

from .audit import _intervals, _plain, push_entries, vault_entries


def line(path, error="", policies=("gitlab-ci",), name="jwt-project_path:securepipe/securepipe-demo:ref_type:branch:ref:main", ua="cosign/v2.5"):
    return json.dumps({"type": "response", "time": "2026-12-12T09:00:00.123Z", "error": error,
                       "auth": {"display_name": name, "policies": list(policies)},
                       "request": {"path": path, "headers": {"user-agent": [ua]}}})


lines = [
    line("transit/sign/cosign/sha2-256"),
    line("transit/verify/cosign"),
    line("auth/jwt/login", name="", policies=()),
    line("sys/audit/file", name="root", policies=("root",), ua="Go-http-client/1.1"),
    line("transit/keys/cosign", name="token-dashboard-ro", policies=("dashboard-ro",), ua="python-httpx/0.28.1"),
    line("transit/keys/cosign", error="2 errors occurred:\n\t* permission denied\n\t* invalid token\n\n", name="", policies=()),
    line("transit/keys/cosign", error="2 errors occurred:\n\t* permission denied\n\t* invalid token\n\n", name="", policies=()),
    json.dumps({"type": "request", "request": {"path": "transit/sign/cosign"}}),
    "not json",
]
v = vault_entries(lines)
whats = [u["what"] for u in v["uses"]]
assert sorted(whats) == ["ci_login", "root", "signed", "verified"], whats            # the routine key read is skipped
signed = next(u for u in v["uses"] if u["what"] == "signed")
assert signed["who"] == "CI job · securepipe/securepipe-demo · main" and signed["key"] == "cosign" and signed["client"] == "cosign/v2.5"
assert next(u for u in v["uses"] if u["what"] == "root")["who"] == "root token"
assert len(v["refused"]) == 1 and v["refused"][0]["count"] == 2 and v["refused"][0]["reason"] == "invalid or expired token"

p = push_entries(['{"time":"2026-12-12T09:00:00Z","user":"dev1","protocol":"ssh","ref":"refs/heads/main","old":"a","new":"b","reason":"no signature"}', "x"])
assert p == [{"time": "2026-12-12T09:00:00Z", "user": "dev1", "protocol": "ssh", "ref": "refs/heads/main", "new": "b", "reason": "no signature"}]

assert _intervals([[0, "1"], [60, "1"], [120, "1"], [600, "1"]], 60) == [(0.0, 120.0), (600.0, 600.0)]
assert _plain("The health check of {{ $labels.service }} ({{ $labels.instance }}) has failed") == "The health check of a service has failed"
print("audit: OK")
