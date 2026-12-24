# Generates catalog/operations.templates.yaml: python3 gen_operations.py catalog/operations.templates.yaml
import yaml, sys
P = "/proxy/securepipe-join/api/demo"
H = {"X-SecurePipe": "1"}
LONG = 900000

def req(sid, name, method, path, timeout=LONG, body=None):
    inp = {"method": method, "path": path, "headers": {**H, **({"content-type": "application/json"} if body else {})}, "timeout": timeout}
    if body: inp["body"] = body
    return {"id": sid, "name": name, "action": "http:backstage:request", "input": inp}

def tmpl(name, title, desc, typ, tags, steps, text, params=None, links=None):
    out = {"text": text}
    if links: out["links"] = links
    return {"apiVersion": "scaffolder.backstage.io/v1beta3", "kind": "Template",
            "metadata": {"name": name, "title": title, "description": desc, "tags": tags},
            "spec": {"owner": "group:default/securepipe", "type": typ, "parameters": params or [], "steps": steps, "output": out}}

IMAGE_PARAM = [{"title": "Image", "properties": {"image": {"title": "Image", "type": "string", "default": "",
    "description": "Leave empty for the image running on K3s. Examples: harbor.lab.local/securepipe/task3-unsigned:test, nginx:1.27, harbor.lab.local/securepipe/app:<tag>"}}}]
docs = []
JOBS = [("commit-signature", "Commit signature check"), ("gitleaks", "Gitleaks: secret scan"),
        ("semgrep", "Semgrep: SAST"), ("trivy-fs", "Trivy: vulnerable libraries"),
        ("sonarqube", "SonarQube"), ("quality-gate", "Quality gate"),
        ("defectdojo-upload", "Upload findings to DefectDojo"), ("kaniko-build", "Build image, push to Harbor"),
        ("sbom-syft", "Generate CycloneDX SBOM"), ("trivy-image", "Scan image"),
        ("cosign-sign", "Sign image with the Vault key"), ("cosign-attest", "Attach SBOM, provenance, scan result"),
        ("cosign-verify", "Verify signature and attestations"), ("deploy-securepipe", "Deploy to K3s"),
        ("vault-jwt-proof", "Short-lived Vault token check")]
steps = [req("pipe", "Start pipeline on main", "POST", f"{P}/pipeline", 60000)]
steps += [req(f"j{i}", f"{job} · {label}", "GET", f"{P}/pipeline/${{{{ steps.pipe.output.body.pipeline }}}}/job/{job}") for i, (job, label) in enumerate(JOBS, 1)]
steps.append(req("sum", "Summary", "GET", f"{P}/pipeline/${{{{ steps.pipe.output.body.pipeline }}}}/summary", 120000))
key = "\n\n".join("${{ steps.j%d.output.body.markdown }}\n\n```\n${{ steps.j%d.output.body.key_lines | join('\\n') }}\n```" % (i, i) for i in range(1, len(JOBS) + 1))
docs.append(tmpl("run-pipeline", "Run CI/CD pipeline",
    "Run the securepipe-demo pipeline on main: scan, build, SBOM, sign with the Vault key, verify, deploy. Each job is shown as a step.",
    "pipeline", ["gitlab", "cosign", "vault"], steps,
    [{"title": "Result", "content": "Pipeline #${{ steps.pipe.output.body.pipeline }}\n\n${{ steps.sum.output.body.markdown }}"},
     {"title": "Job logs", "content": key}],
    links=[{"title": "Open pipeline in GitLab", "url": "${{ steps.pipe.output.body.web_url }}"}]))
docs.append(tmpl("deploy-image", "Deploy image to K3s",
    "Create a pod from any image in namespace securepipe-app. Kyverno checks its signature and attestations against the Vault key and admits or rejects it. The test pod is deleted right after.",
    "deployment", ["kyverno", "k3s"],
    [req("dep", "Submit pod to K3s (Kyverno admission)", "POST", f"{P}/deploy-image", 180000, {"image": "${{ parameters.image }}"})],
    [{"title": "Result", "content": "${{ steps.dep.output.body.markdown }}"}], IMAGE_PARAM,
    [{"title": "Application pods", "url": "/catalog/default/component/securepipe-demo/kubernetes"}]))
docs.append(tmpl("verify-image", "Verify image",
    "Use cosign and the Vault public key to check the signature, SBOM, provenance and scan result bound to the image digest, plus what Harbor stores for that digest.",
    "supply-chain", ["cosign", "harbor", "sbom"],
    [req("v", "cosign verify / verify-attestation", "POST", f"{P}/verify-image", 300000, {"image": "${{ parameters.image }}"})],
    [{"title": "Result", "content": "${{ steps.v.output.body.markdown }}"}], IMAGE_PARAM))
docs.append(tmpl("security-overview", "Security overview",
    "Signing key and CI permissions in Vault, vulnerabilities in DefectDojo, Kyverno policies in force.",
    "report", ["vault", "defectdojo", "kyverno"],
    [req("o", "Read Vault, DefectDojo, Kyverno", "GET", f"{P}/overview", 120000)],
    [{"title": "Result", "content": "${{ steps.o.output.body.markdown }}"}]))
CASES = [("1", "Signed image from the pipeline"), ("2", "Unsigned image pushed by hand to Harbor"),
         ("3", "CI tag repointed to another digest"), ("4", "Image from docker.io"),
         ("5", "Signed image with a Critical CVE"), ("6", "Signed image without a scan attestation")]
steps = [req("start", "Start test suite", "POST", f"{P}/start/kyverno")]
steps += [req(f"c{n}", label, "GET", f"{P}/wait/${{{{ steps.start.output.body.job }}}}?case={n}") for n, label in CASES]
steps.append(req("result", "Summary", "GET", f"{P}/result/${{{{ steps.start.output.body.job }}}}"))
docs.append(tmpl("admission-policy-test", "Admission policy test",
    "Regression suite for Kyverno and Harbor: 6 kinds of image are submitted to the real cluster; records which are admitted, which are rejected, and why.",
    "security-test", ["kyverno", "harbor"], steps,
    [{"title": "Result", "content": "${{ steps.result.output.body.markdown }}"}]))
for name, title, desc, scene, label, tags in [
    ("check-precommit-gitleaks", "Gitleaks pre-commit hook check",
     "Try to commit a randomly generated fake AWS key in a copy of the repo and record what the Gitleaks hook does. The key is never printed and nothing is pushed.",
     "gitleaks-commit", "Commit a fake key", ["gitleaks"]),
    ("check-ci-secret", "CI secret scan check",
     "Commit a fake key with --no-verify (skipping the hook) to a temporary branch, open an MR and record the pipeline result. Branch and MR are removed afterwards.",
     "gitleaks-ci", "Push temporary branch, wait for MR pipeline", ["gitleaks", "gitlab"]),
    ("check-mr-workflow", "Merge request workflow check",
     "As user dev1: try to push straight to main, then push a branch and open an MR; record the permissions and which jobs the MR pipeline runs. Branch and MR are removed afterwards.",
     "mr-flow", "Push to main, push branch, open MR, wait for pipeline", ["gitlab", "rbac"])]:
    docs.append(tmpl(name, title, desc, "security-test", tags,
        [req("start", label, "POST", f"{P}/start/{scene}"), req("result", "Result", "GET", f"{P}/result/${{{{ steps.start.output.body.job }}}}")],
        [{"title": "Result", "content": "${{ steps.result.output.body.markdown }}\n\n```\n${{ steps.result.output.body.tail }}\n```"}]))
for name, title, desc, typ, tags, method, path, label in [
    ("incident-attack", "Penetration test: replace the application image",
     "Simulate an attacker holding a leaked CI robot secret: push a foreign image to Harbor, then point deployment securepipe-app at it. Records how the system reacts and how fast.",
     "security-test", ["red-team", "harbor", "kyverno"], "POST", "incident/attack", "Push foreign image, patch deployment"),
    ("incident-alerts", "Security alerts",
     "Blocked deployments, time to detect (MTTD) and the PolicyViolation events Kyverno recorded in the cluster.",
     "incident-response", ["blue-team", "kyverno"], "GET", "incident/alerts", "Read alerts"),
    ("incident-respond", "Quarantine foreign images",
     "Remove the images of open incidents from Harbor, with Harbor's audit trail (who pushed, when) and time to respond (MTTR).",
     "incident-response", ["blue-team", "harbor"], "POST", "incident/respond", "Delete images, read Harbor audit log"),
    ("incident-recover", "Post-incident recovery check",
     "Is the application healthy, is it running the signed digest, and what happens when the same attack is repeated.",
     "incident-response", ["blue-team", "cosign", "kyverno"], "POST", "incident/recover", "Check application, repeat the attack")]:
    docs.append(tmpl(name, title, desc, typ, tags, [req("s", label, method, f"{P}/{path}", 600000)],
        [{"title": "Result", "content": "${{ steps.s.output.body.markdown }}"}]))
with open(sys.argv[1], "w") as f:
    f.write("# Operations and security checks as Self-service templates. Each step calls\n"
            "# onprem/portal/lab_actions.py through the portal proxy (/api/proxy/securepipe-join/api/demo/...).\n")
    yaml.safe_dump_all(docs, f, allow_unicode=True, sort_keys=False, width=200)
