<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="onprem/docs/assets/securepipe-banner-dark.svg">
  <img src="onprem/docs/assets/securepipe-banner-light.svg" alt="SecurePipe: scan it, sign it, verify it" width="100%">
</picture>

<br>

**A software supply-chain pipeline that only lets images it built, scanned and signed reach production.**

[![Security Scan](https://github.com/zahardlazy/securepipe-demo/actions/workflows/security.yml/badge.svg?branch=main)](https://github.com/zahardlazy/securepipe-demo/actions/workflows/security.yml)
[![Deploy to ECS](https://github.com/zahardlazy/securepipe-demo/actions/workflows/deploy.yml/badge.svg)](https://github.com/zahardlazy/securepipe-demo/actions/workflows/deploy.yml)
![Signing](https://img.shields.io/badge/signing-Cosign%20%2B%20Vault%20transit-c9190b)
![Admission](https://img.shields.io/badge/admission-Kyverno%20Enforce-1f6feb)
![SBOM](https://img.shields.io/badge/SBOM-CycloneDX-2ea44f)
![License cost](https://img.shields.io/badge/license%20cost-%240-555)

[How it works](#how-it-works) ·
[Pipeline](#the-pipeline) ·
[Network](#network) ·
[Run it](#run-the-lab) ·
[Proof](#proof) ·
[Docs](#documentation)

</div>

---

> [!WARNING]
> `app/app.py` is a **deliberately vulnerable** Flask app. It carries seeded flaws (AWS's public example key, SQL injection, outdated libraries) so the scanners have something to catch. Do not deploy it anywhere real.

## Why

Scanners find problems, but on their own they do not stop a vulnerable or tampered image from running. SolarWinds (2020), XZ Utils (2024) and `tj-actions/changed-files` (2025) were all attacks on the build and distribution step, not on application code.

SecurePipe closes that gap. Every image is scanned, built, described by an SBOM and signed **by digest** with a key that never leaves HashiCorp Vault. The cluster then refuses any image that is not signed with that key or is missing its evidence.

## How it works

```mermaid
flowchart TB
    DEV["Developer<br/>pre-commit Gitleaks, signed commits"] --> GL["GitLab CE"]
    GL --> CI["GitLab Runner<br/>scan + quality gate"]
    CI -->|"Kaniko push"| HB[("Harbor<br/>securepipe/*")]
    CI <-->|"id_token → 15 min token<br/>transit/sign"| VA["Vault<br/>transit key: cosign"]
    CI -->|"deploy by digest"| K3S["K3s"]
    HB -. "pull" .-> K3S
    K3S --> KY{"Kyverno<br/>verifyImages"}
    KY -->|"signature + SBOM + provenance<br/>+ 0 Critical"| ALLOW(["ALLOW"])
    KY -->|"unsigned / unknown registry /<br/>Critical CVE / no scan evidence"| DENY(["DENY"])
    classDef ok fill:#d1fae5,stroke:#059669,color:#064e3b
    classDef bad fill:#fee2e2,stroke:#c9190b,color:#7f1d1d
    class ALLOW ok
    class DENY bad
```

| Threat | Where it is stopped |
|---|---|
| Leaked secret | Gitleaks at `pre-commit` on the developer machine, then again over the full history in CI |
| Vulnerable code or dependency | Semgrep, Trivy and SonarQube in CI; the quality gate fails the pipeline on any Critical outside the accepted baseline |
| Unsigned commit | Server-side `pre-receive` hook on `main`, plus a `commit-signature` job on every branch |
| Tampered or foreign image | Cosign signature by digest, checked by Kyverno at admission; CI tags in Harbor are immutable |
| Stolen CI credentials | No long-lived keys in CI: Vault tokens live 15 minutes, Harbor robots rotate, the signing key cannot be exported |

## The pipeline

<table>
<tr>
<td align="center"><b>1 · Secrets</b><br><sub>Gitleaks</sub></td>
<td align="center"><b>2 · SAST / SCA</b><br><sub>Semgrep 1.181.0<br>Trivy 0.76.1<br>SonarQube</sub></td>
<td align="center"><b>3 · Gate</b><br><sub><code>quality_gate.py</code><br>Critical = fail</sub></td>
<td align="center"><b>4 · Build</b><br><sub>Kaniko → Harbor<br>by digest</sub></td>
<td align="center"><b>5 · SBOM</b><br><sub>Syft 1.55.0<br>CycloneDX</sub></td>
<td align="center"><b>6 · Sign</b><br><sub>Cosign 3.1.4<br><code>hashivault://cosign</code></sub></td>
<td align="center"><b>7 · Deploy</b><br><sub>K3s + Kyverno<br>Enforce</sub></td>
</tr>
</table>

- **Merge requests** run up to the quality gate. Build, sign and deploy run only on `main`, after a reviewer merges.
- **`cosign attest`** attaches three attestations to the same digest: the CycloneDX SBOM, SLSA provenance and a Trivy vulnerability summary. Kyverno requires all three and `critical = 0`.
- **DefectDojo** collects the Semgrep and Trivy findings into one deduplicated view.
- **A denied deploy** opens a GitLab issue labelled `admission-deny` within about a minute.
- Pipeline definition: [`onprem/ci/.gitlab-ci.yml`](onprem/ci/.gitlab-ci.yml). Admission policies: [`onprem/k8s/`](onprem/k8s).

### Secrets and keys

| What | How CI gets it | Lifetime |
|---|---|---|
| Vault token | GitLab `id_token` (JWT) → role `gitlab-ci` | 15 min |
| Signing key | Vault transit key `cosign` (ECDSA P-256), never exported | — |
| Harbor push credential | Two robot accounts rotated by a systemd timer and published to Vault KV | rotated every 7.5 min |
| Deploy token for K3s | Vault Kubernetes secrets engine, role `ci-deployer` | 15 min |

## Network

The lab runs on one Windows 11 + WSL2 host, split into 802.1Q VLANs behind a pfSense CE firewall with default deny.

| VLAN | Subnet | Hosts |
|---|---|---|
| 10 · Dev | `192.168.1.0/24` | developer workstation |
| 100 · Security infra | `192.168.10.0/24` | GitLab, Runner, Vault, SonarQube, DefectDojo, Harbor |
| 200 · Production | `192.168.20.0/24` | K3s server and workers, Kyverno |

Production can extend to a second machine over WireGuard, which carries VLAN 200 only ([`onprem/docs/multihost.md`](onprem/docs/multihost.md)).

### Cloud fallback

The same signed image also runs on **AWS**. Terraform in [`infra/`](infra) builds ECR and ECS Fargate, and the [`Deploy to ECS`](.github/workflows/deploy.yml) workflow redeploys the pinned digest through GitHub OIDC, with no AWS keys stored in the repository.

## Stack

| Layer | Tools |
|---|---|
| Source and CI | GitLab CE, GitLab Runner (Docker executor), pre-commit |
| Scanning | Gitleaks, Semgrep, Trivy, SonarQube Community, DefectDojo |
| Build and supply chain | Kaniko, Syft, Cosign, SLSA provenance |
| Secrets | HashiCorp Vault (transit, JWT auth, KV, Kubernetes secrets engine) |
| Registry | Harbor |
| Runtime | K3s, Kyverno, Traefik, Headlamp, Policy Reporter |
| Network | pfSense CE, 802.1Q VLANs, nginx edge with a local CA (mkcert) |
| Cloud | AWS ECR, ECS Fargate, Terraform, GitHub Actions OIDC |

## Run the lab

Requirements: Windows 11 with WSL2 (Ubuntu 24.04, systemd on, about 24 GB RAM for WSL) and Docker Engine with the Compose plugin inside WSL. Clone into the WSL home, not under `/mnt/c`.

```bash
git clone https://github.com/zahardlazy/securepipe-demo.git ~/securepipe-demo
```

Create `onprem/.env` (git-ignored). The variables each service needs are recorded step by step in [`onprem/docs/RUNLOG.md`](onprem/docs/RUNLOG.md). Then start the lab:

```bash
cd ~/securepipe-demo/onprem && ./up.sh
```

```bash
cd ~/securepipe-demo/onprem && ./vault-unseal.sh
```

`up.sh` creates the `lab` network, starts every service and the k3d cluster, and waits until they are healthy. `vault-unseal.sh` reads the unseal keys from `~/secrets` and never prints them. `./down.sh` stops everything and keeps the data.

## Proof

```bash
bash ~/securepipe-demo/onprem/tests/run_all.sh
```

| Check | Result |
|---|---|
| GitLab pipeline on `main` | 15 / 15 jobs passed |
| Kyverno admission ([`demo-kyverno.sh`](onprem/demo/demo-kyverno.sh)) | 6 / 6: signed image allowed; unsigned image, image from Docker Hub, image with a Critical CVE and image without scan evidence denied; repointing a CI tag refused |
| pfSense policy probes between VLANs | 638 probes, 0 deviations |
| VLAN service tests | 26 passed |
| Commit signature gate | 5 passed |

Recorded output lives next to the docs, for example [`task3-kyverno-proof.txt`](onprem/docs/task3-kyverno-proof.txt).

## Repository layout

```text
app/                  deliberately vulnerable demo app (Flask)
docs/                 scan baselines, accepted findings, quality gate notes
.github/workflows/    GitHub Actions: security scan, build, deploy to ECS
infra/                Terraform for the AWS fallback
onprem/
  compose/            GitLab, Runner, Vault, nginx edge
  ci/                 .gitlab-ci.yml and pipeline scripts
  k8s/                Kyverno policies and test manifests
  vault/              policies and auth config (no secrets)
  pfsense/, vlan-lab/ firewall config generator and VLAN topology
  demo/, tests/       demo scripts and the lab test suite
  docs/               architecture, demo script, run log
```

## Documentation

| Document | Content |
|---|---|
| [`onprem/docs/architecture.md`](onprem/docs/architecture.md) | What is installed, data flows and known limits (Vietnamese) |
| [`onprem/docs/demo-script.md`](onprem/docs/demo-script.md) | 8–10 minute demo walkthrough |
| [`onprem/docs/RUNLOG.md`](onprem/docs/RUNLOG.md) | Every step taken to build the lab, with how to verify it |
| [`docs/quality-gate.md`](docs/quality-gate.md) | Quality gate rules and the accepted-findings baseline |
| [`docs/slsa-provenance.md`](docs/slsa-provenance.md) | How provenance is generated |

## Team C1NE.10

| Member | Role |
|---|---|
| Mlo | Team lead, architecture and pipeline |
| Phúc | QA and Scrum Master |
| Thế | Infrastructure: GitLab, Vault, TLS |
| Hiếu | Security, Kyverno and attack tests |

<div align="center">
<br>
<img src="onprem/docs/assets/securepipe-logo.svg" width="40" alt="SecurePipe logo">
<br>
<sub>SecurePipe · scan it, sign it, verify it</sub>
</div>
