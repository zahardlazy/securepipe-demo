# RUNLOG - SecurePipe on-prem shift (branch `onprem/shift`)

Format per entry: what ran, result, how to verify. Appended chronologically.
Environment: Windows 11 + WSL2 Ubuntu-24.04; repo at `~/securepipe-demo`; every command runs inside WSL via `wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo && <cmd>"`.

## 2026-10-31

### Step 0 - preflight checks (no repo changes)
- `git branch --show-current && docker ps && free -h && ls`
  - Result: branch `onprem/shift`; Docker engine OK (0 containers); 23 GiB RAM / 8 GiB swap; expected repo files present.
  - Verify: re-run `wsl -d Ubuntu-24.04 -- bash -lc 'cd ~/securepipe-demo && git branch --show-current && docker ps'`
- Read `AGENTS.md` - rules acknowledged and binding for the session.
- File-write method test (stdin pipe + `tr -d "\r"`): wrote `onprem/.write-test`; `cat -A` showed LF-only line endings (no `^M`); file deleted afterwards.
  - Verify: `ls onprem/` shows no `.write-test`.
- Recon: `which mkcert` -> NOT installed (blocking, reported to human); `docker network ls` -> no `lab` network; `onprem/docs/` empty; `git status --short` clean.

### P0-1 - Base + CA (in progress)
- Created Docker network `lab` (user-defined bridge, subnet 172.18.0.0/16, gateway 172.18.0.1).
  - Command: `docker network create lab`
  - Result: OK - network id `6353cac998ea` visible in `docker network ls`.
  - Verify: `docker network inspect lab`
- Added `onprem/certs/make-certs.sh` - reproducible CA + per-host cert generation via mkcert. CA stays in mkcert CAROOT (default `~/.local/share/mkcert`), leaf material goes to `~/lab-certs`; both OUTSIDE the repo. No `mkcert -install` (system trust store would need sudo; services get the CA mounted instead).
- Added `onprem/certs/.gitignore` - blocks `*.crt`/`*.key`/`*.pem`/`out/` from ever being committed.
  - Verify: `cat onprem/certs/make-certs.sh onprem/certs/.gitignore`
- PENDING (blocked on human approval): install mkcert. Options reported: (A) user-local binary in `~/.local/bin` - no sudo; (B) `sudo apt-get install mkcert`. No sudo has been run so far.

### P0-1 continued - mkcert installed (human approved Option A: user-local binary, no sudo)
- Downloaded official prebuilt mkcert v1.4.4 (statically linked ELF) to `~/.local/bin/mkcert`, chmod +x.
  - Command: `mkdir -p ~/.local/bin && curl -fSL -o ~/.local/bin/mkcert "https://dl.filippo.io/mkcert/latest?for=linux/amd64" && chmod +x ~/.local/bin/mkcert`
  - sha256: 6d31c65b03972c6dc4a14ab429f2928300518b26503f58723e532d1b0a3bbb52
  - Verify: `wsl -d Ubuntu-24.04 -- bash -lc '~/.local/bin/mkcert -version'` -> `v1.4.4`

### P0-1 continued - CA + certificates generated
- First `make-certs.sh` run FAILED: mkcert v1.4.4 has no `-create-ca` subcommand (`flag provided but not defined: -create-ca`). Fixed by rewriting the script (v2): mkcert auto-creates the CA in CAROOT on the first cert-generation call. Still no `mkcert -install` (system trust store would need sudo).
- `onprem/certs/make-certs.sh` (v2) SUCCEEDED:
  - CA in CAROOT `~/.local/share/mkcert/`: `rootCA.pem` + `rootCA-key.pem` (mode 0400) - OUTSIDE the repo.
  - Leaf material in `~/lab-certs/`: `gitlab.lab.local.crt/.key`, `vault.lab.local.crt/.key`, `harbor.lab.local.crt/.key`, plus public copy `lab-rootCA.pem` for mounting into containers.
  - Leaf certs valid until 2029-01-31; CA valid 2026-10-31 to 2036-10-31.
  - SAN check: `openssl x509 -in ~/lab-certs/gitlab.lab.local.crt -noout -ext subjectAltName` -> `DNS:gitlab.lab.local`.
  - Verify: re-run `bash onprem/certs/make-certs.sh` (idempotent; reuses the existing CA).

### P0-1 acceptance test - service-to-service TLS: PASSED
- `onprem/certs/test-tls.sh`:
  1. Throwaway `nginx:stable-alpine` (digest sha256:0e52bd054126) on network `lab`, alias `gitlab.lab.local`, serving HTTPS 443 with the gitlab cert (config written via docker exec; `nginx -t` + reload).
  2. `curlimages/curl:8.11.1` (digest sha256:c1fe1679c34d) on the same network curls `https://gitlab.lab.local/` with the lab CA trusted - NO `-k`.
  3. Result: `HTTP_CODE=200`, `BODY=P0-1 TLS OK`. `TRUST_MODE=cacert-flag`: the image lacks a working `update-ca-certificates`, so curl trusted the CA via `--cacert` (full chain + hostname verification still enforced).
  4. Both throwaway containers removed (verified: `docker ps -a --filter name=p01-` empty).
  - Verify: `bash onprem/certs/test-tls.sh`

### P0-1 notes for the human
- mkcert CAROOT: `/home/starfall/.local/share/mkcert` (from Windows: `\\wsl$\Ubuntu-24.04\home\starfall\.local\share\mkcert\rootCA.pem`).
- CA is NOT in the WSL system trust store (needs sudo; not requested) and NOT in Windows (human imports it; commands in the session report).
- Host-level `curl https://gitlab.lab.local` (AGENTS.md P0 test) becomes meaningful once the real GitLab/Harbor containers run (P0-2/P0-4) and `/etc/hosts` maps the names; the container-to-container proof above is the P0-1 acceptance per the session instructions.

## Task 0 - AGENTS.md amendments (2026-11-01)
- Added `Network and ports plan` (edge proxy: nginx `edge` on `lab` carrying the three host aliases, the only service publishing host ports 443/80 with 80 redirecting to https, TLS from `~/lab-certs`, server_name routing to plain-HTTP backends that publish no host ports, X-Forwarded-Proto https everywhere, Harbor: client_max_body_size 0 + proxy_request_buffering off) and `Lab operations requirements` (onprem/up.sh, down.sh, vault-unseal.sh reading `~/secrets` without printing, restart unless-stopped, healthchecks everywhere).
- Pre-commit test: AGENTS.md instructs generating a fake AWS access key at test time (AKIA + 16 random chars from [A-Z2-7]); no literal key is committed.
- Verify: `git show HEAD -- AGENTS.md`

### Stage a - sign (cosign 3.1.4, Vault transit, tlog off) - DONE
- cosign-sign job added (stage: sign, after sbom). Pipeline 26 green incl. cosign-sign (job 101).
- cosign v3.1.4 pinned; release asset names verified via the GitHub release API first; sha256 verified in-job against cosign_checksums.txt; job image pinned by digest (alpine@sha256:d9e85...).
- Signs IMAGE@digest with --key hashivault://cosign using the short-lived Vault token from the JWT login (role gitlab-ci, ref=main only). CA trusted via VAULT_CACERT and SSL_CERT_FILE (runner-mounted lab-rootCA.crt).
- cosign v3.1.4 findings (verified against --help and live tests): --tlog-upload=false is rejected; replaced with an EMPTY signing config (cosign signing-config create, no services) via --signing-config. Trade-off: no public transparency-log entry (no Rekor/Fulcio in the lab), SLSA L1 posture.
- cosign signs PREHASHED payloads via transit/sign/cosign/sha2-256; the gitlab-ci Vault policy was extended with the hash-algorithm paths, still scoped to the cosign key only (onprem/vault/policy/gitlab-ci.hcl, commit 264037f).
- Fixes along the way: (1) CI lint API caught a YAML plain-scalar colon split; (2) sha256sum -c must run in /tmp where the asset file lives; (3) Vault policy algorithm paths (403 permission denied).
- How to verify: pipeline 26 cosign-sign job log ends with COSIGN-SIGN-OK; cosign tree on the image digest shows the sign/v1 referrer in Harbor.

## STATUS
- Stage a (sign): DONE - pipeline ${LATEST} green incl. cosign-sign (cosign 3.1.4, Vault transit key, empty signing config, no tlog).
- Stage b (attest): DEPLOYED - SBOM (cyclonedx) + provenance (slsaprovenance1, SLSA L1 honest scope) - awaiting pipeline result.
- generate_provenance.sh rewritten for GitLab CI variables (CI_PROJECT_URL, CI_COMMIT_SHA, CI_JOB_URL, CI_PIPELINE_ID, CI_RUNNER_*).
- Vault policy: gitlab-ci now allows the transit sign/verify hash-algorithm paths (cosign prehashed signing).
- Known lab quirk (drives the stage-c design): verify-attestation with --key hashivault:// POSTs the whole DSSE payload to Vault transit/verify through the edge proxy; the vault route has no client_max_body_size override (nginx 1MB default), so payloads >= ~1.4MB (the real syft SBOM DSSE) are silently skipped by verify. Stage c will verify attestations locally with the exported public key (cosign public-key).
- Not done yet: verify stage (c), quality gate (d), negative tests, onprem/demo scripts, K3s/Kyverno (batch 6).
