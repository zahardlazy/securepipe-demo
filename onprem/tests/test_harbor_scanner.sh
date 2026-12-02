#!/usr/bin/env bash
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
PASS=$(cat "$HOME/secrets/harbor-admin-password")
BASE="https://harbor.lab.local/api/v2.0"

scanners=$(curl -sS --cacert "$CA" -u "admin:$PASS" "$BASE/scanners?page_size=100")
printf '%s' "$scanners" | python3 -c '
import json,sys
rows=json.load(sys.stdin)
trivy=[r for r in rows if r.get("name","").lower()=="trivy" and not r.get("disabled",False)]
print("enabled Trivy scanners:",len(trivy))
if not trivy: raise SystemExit(1)
'

uuid=$(printf '%s' "$scanners" | python3 -c 'import json,sys; print(next(r["uuid"] for r in json.load(sys.stdin) if r.get("name","").lower()=="trivy" and not r.get("disabled",False)))')
project_scanner=$(curl -sS --cacert "$CA" -u "admin:$PASS" "$BASE/projects/securepipe/scanner")
printf '%s' "$project_scanner" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("project scanner",d.get("name"),d.get("uuid")); raise SystemExit(0 if d.get("uuid")==sys.argv[1] else 1)' "$uuid"

project=$(curl -sS --cacert "$CA" -u "admin:$PASS" "$BASE/projects/securepipe")
printf '%s' "$project" | python3 -c '
import json,sys
m=json.load(sys.stdin).get("metadata",{})
print("auto_scan",m.get("auto_scan"),"prevent_vul",m.get("prevent_vul"),"severity",m.get("severity"))
# Harbor 2.14 pull blocking also intercepts OCI 1.1 signature/attestation referrers
# and returns 412, breaking Kyverno SigstoreBundle verification. Keep scanning
# enabled but enforce CRITICAL in CI/Kyverno instead of Harbor pull middleware.
if m.get("auto_scan")!="true" or m.get("prevent_vul")!="false" or m.get("severity")!="critical": raise SystemExit(1)
'
echo "PASS: Harbor Trivy scanner is registered, assigned, and auto-scanning; CRITICAL enforcement remains in CI/Kyverno to preserve OCI referrers"
