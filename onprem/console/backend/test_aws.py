"""Run: .venv/bin/python -m backend.test_aws (from onprem/console). Lines as the hook wrote them on 12 December 2026."""
from datetime import datetime

from .aws import _link, _short_error, parse_decision

ms = lambda iso: int(datetime.fromisoformat(iso).timestamp() * 1000)

acct = "0" * 3 + "123456789"  # a made-up 12-digit account number
repo = f"{acct}.dkr.ecr.ap-southeast-2.amazonaws.com/securepipe-lab-demo"
ok = parse_decision(ms("2026-12-12T06:57:04.939+00:00"), f"2026-12-12T06:57:04.939Z\tid\tINFO\tALLOW {repo}@sha256:{'c' * 64}: "
                                   "signature, SBOM, provenance and scan summary are valid")
assert ok == {"time": "2026-12-12T06:57:04.939000Z", "decision": "ALLOW", "image": "securepipe-lab-demo",
              "digest": "sha256:" + "c" * 64, "reason": "signature, SBOM, provenance and scan summary are valid"}, ok
bad = parse_decision(ms("2026-12-12T06:59:09.775+00:00"), f"x\tINFO\tDENY {repo}@sha256:{'e' * 64}: no valid signature, SBOM, provenance, scan summary")
assert bad["decision"] == "DENY" and bad["reason"].startswith("no valid signature"), bad
unknown = parse_decision(1, f"x\tINFO\tDENY unknown image: User: arn:aws:sts::{acct}:assumed-role/x is not authorized")
assert unknown["image"] == "unknown image" and unknown["digest"] is None and acct not in unknown["reason"], unknown
assert parse_decision(1, "START RequestId: abc Version: $LATEST") is None
assert parse_decision(1, "REPORT RequestId: abc Duration: 812 ms") is None

deps = [{"time": "2026-12-12T06:59:07Z"}, {"time": "2026-12-12T06:57:02Z"}]
_link(deps, [{"time": "2026-12-12T06:59:09.775Z", "decision": "DENY", "digest": "sha256:e"},
             {"time": "2026-12-12T06:57:04.939Z", "decision": "ALLOW", "digest": "sha256:c"}])
assert [d["decision"] for d in deps] == ["DENY", "ALLOW"], deps

assert "make-key.sh" in _short_error(b"The config profile (securepipe-console) could not be found")
assert acct not in _short_error(f"An error occurred (AccessDeniedException): User: arn:aws:iam::{acct}:user/x")
print("aws: OK")
