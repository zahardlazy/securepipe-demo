# AGENTS.md — SecurePipe on-prem shift (team C1NE.10)

## Goal
Build an on-prem variant of SecurePipe on ONE Linux host (32 GB RAM) that proves the full supply-chain flow:
commit -> scan -> build -> SBOM -> sign -> push -> admission check -> ALLOW/DENY.
Stack: GitLab CE + Runner, HashiCorp Vault, Harbor, Kaniko, Gitleaks, Semgrep, Trivy, Syft, Cosign, K3s + Kyverno. DefectDojo is optional.

## Hard rules (do not break)
1. Do NOT modify `main`, `.github/workflows/*`, `infra/` or anything AWS. The GitHub Actions + ECS pipeline is the fallback demo and must keep working.
2. Work only on branch `onprem/shift` and inside the `onprem/` directory (plus the lab host).
3. Never commit secrets: Vault unseal keys, root tokens, cosign keys, GitLab root password, registry passwords. Use `onprem/.env` (gitignored) and print only where to find them.
4. Ask the human before: installing host packages with sudo, changing host networking/firewall, deleting volumes, or anything outside `onprem/`.
5. Append every step you finish to `onprem/docs/RUNLOG.md` (what ran, result, how to verify). Keep commands reproducible.
6. If a step fails twice, stop, write the error and your best hypothesis into RUNLOG, and move to the next independent task.

## Target layout
```
onprem/
  compose/        gitlab, runner, vault, harbor, (defectdojo)
  ci/             .gitlab-ci.yml, scripts/ (quality_gate.py, generate_provenance.sh ported from .github/scripts)
  k8s/            kyverno policies, test manifests
  vault/          policy + auth config (no secrets)
  certs/          local CA scripts only (no private keys committed)
  docs/           RUNLOG.md, architecture.md, demo-script.md
```

## Host assumptions
- The host is Windows 11 running WSL2 (Ubuntu 24.04, systemd enabled, ~24 GB RAM allotted via `.wslconfig`). You run INSIDE the WSL Ubuntu shell, in the repo cloned under `~/` (never under `/mnt/c`). Docker Engine + Compose plugin are installed in WSL.
- Hostnames: `gitlab.lab.local`, `vault.lab.local`, `harbor.lab.local` resolve to 127.0.0.1 for the human's browser (Windows hosts file) and for CLI use in WSL (`/etc/hosts`).
- Service-to-service traffic must NOT use 127.0.0.1. Create one user-defined Docker network `lab`; give each service a network alias equal to its hostname above and attach the runner, Kaniko jobs and the K3s cluster to it. Run K3s as `k3d` (K3s in Docker) on the `lab` network unless systemd K3s works cleanly. Trust the local CA inside every container that talks to Harbor/GitLab/Vault.
- For browser access from Windows, the human must trust the CA in the Windows certificate store: after you create the CA, print the exact `mkcert -CAROOT` path and the copy/import commands for the human; do not try to touch Windows yourself.
- If your tool shell runs on Windows (PowerShell/cmd) instead of inside WSL, ALL lab commands must be wrapped as `wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo && <command>"`. The repo lives at `~/securepipe-demo` in WSL (Windows path: `\\wsl$\Ubuntu-24.04\home\starfall\securepipe-demo`); never create or edit lab files under `C:\`. Check first with `wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo && git branch --show-current && docker ps"`; it must print `onprem/shift` and not fail. If it fails, stop and tell the human.
- Never read or use anything on the Windows side outside the repo: no `C:\Users\*\.aws`, no browser profiles, no Windows environment variables, no Windows credential stores. Inside WSL, do not look in `/mnt/c`, except the single CA file the human explicitly points you to.
- Quote multi-line shell carefully when wrapping with `wsl ... bash -lc`; prefer writing a script file under `onprem/` and running it, to avoid quoting bugs. Do not use `sudo`, edit `/etc`, or change the Windows hosts file without asking the human first.
- One local CA signs all certs (mkcert or step-ca). Install the CA into: runner, Kaniko jobs, K3s (`registries.yaml`), Kyverno. Do not use `--insecure` flags.
- RAM budget (estimates): GitLab 4-6 GB, Harbor 3-4 GB, K3s 1-2 GB, Vault < 1 GB, DefectDojo ~3 GB. Tune GitLab (puma/sidekiq concurrency) down if needed.

## Network and ports plan
- One nginx container named `edge` on network `lab` carries the network aliases `gitlab.lab.local`, `vault.lab.local`, `harbor.lab.local` and is the ONLY service publishing host ports: 443 (TLS) and 80 (permanent redirect to https).
- `edge` terminates TLS with the mkcert certificates from `~/lab-certs` and routes by `server_name` to the backends over plain HTTP inside `lab`.
- Backends (GitLab CE, Harbor, Vault) publish NO host ports and listen on plain HTTP inside the `lab` network; they are reachable from Windows/WSL only through `edge`.
- Git over HTTPS only; no SSH exposure.
- All proxied routes pass `X-Forwarded-Proto https`. Harbor routes additionally set `client_max_body_size 0` and `proxy_request_buffering off` (stream large image pushes without buffering).

## Lab operations requirements
- Committed helper scripts under `onprem/`: `up.sh` (ensure network + start all services), `down.sh` (stop all services, keep volumes/data), `vault-unseal.sh` (reads unseal keys from `~/secrets`, never prints them).
- Every long-running service runs with `restart: unless-stopped`.
- Every service defines a Docker healthcheck; `up.sh` waits for healthy state before returning.

## Tasks, in order (each has an acceptance test)

### P0 — must work first
1. **Base + CA.** Docker, local CA, hostnames. *Test:* `curl https://gitlab.lab.local` and `https://harbor.lab.local` succeed without `-k`.
2. **GitLab CE + Runner (Docker executor).** Import `app/`, `Dockerfile`, `requirements.txt`. *Test:* a hello-world job runs on the runner.
3. **Vault (file storage, TLS).** Enable `transit` with an `ecdsa-p256` key named `cosign`; enable JWT auth trusting GitLab `id_tokens`; policy allows only sign/verify on that key; token TTL 15 min. *Test:* a CI job obtains a short-lived token and calls `transit/sign`.
4. **Harbor.** Project `securepipe`, robot account for CI (stored in Vault KV, read via the JWT role). *Test:* push/pull a test image.
5. **Pipeline `onprem/ci/.gitlab-ci.yml`** with stages: `secrets` (Gitleaks) -> `sast-sca` (Semgrep pinned 1.181.0, Trivy fs) -> `build` (Kaniko -> Harbor) -> `sbom` (Syft, CycloneDX) -> `sign` (`cosign sign --key hashivault://cosign` by digest; `cosign attest` for SBOM and provenance) -> `gate` (port `quality_gate.py` + `docs/accepted-findings.json`: Critical fails). Use `set -o pipefail` in every script step. Always reference images by digest. *Test:* green run produces a signed image, SBOM attestation and provenance attestation in Harbor; `cosign verify --key hashivault://cosign <image@digest>` passes.

### P1 — admission control (the headline feature)
6. **K3s + Kyverno.** Policy `verifyImages`: images from `harbor.lab.local/securepipe/*` must carry a valid Cosign signature against the Vault-exported public key; optionally require the SBOM attestation. Mode `Enforce`. *Tests:*
   - signed image from the pipeline -> Pod ALLOWED
   - unsigned image pushed manually -> Pod DENIED
   - image whose tag was repointed to a different digest -> DENIED
7. **Deploy job** applies a manifest to K3s (kubeconfig stored in Vault, not in repo).

### P2 — only if P0 and P1 are green
8. **DefectDojo** (compose). CI uploads Semgrep/Trivy SARIF/JSON via API; one dashboard with deduplicated findings.
9. Skip SonarQube (Semgrep already covers SAST). VLAN 10/100/200 and pfSense are shown on the diagram only.

## Pre-commit test (developer workstation)
`.pre-commit-config.yaml` + `.gitleaks.toml` already exist in the repo; reuse them. *Test:* committing a file containing a fake AWS access key generated at test time (`AKIA` + 16 random chars from `[A-Z2-7]`) is blocked; never commit such a literal key.

## Deliverables
- `onprem/docs/architecture.md`: logical diagram (Mermaid) of what is actually installed and the data flows between components; list of installed vs not installed.
- `onprem/docs/demo-script.md`: 8-10 minute script covering the five tests above plus expected output.
- `onprem/docs/RUNLOG.md`: complete step log.

## Definition of done for the midterm demo
P0 fully green and P1 tests 6a-6c green, reproducible from `onprem/` with documented commands. If P0 is not green by 04/11, stop expanding scope and tell the human so they can demo the GitHub Actions + ECS pipeline instead.
