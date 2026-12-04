# Dynamic credentials and keyless signing assessment

Date: 2026-11-25  
Scope: SecurePipe on-prem lab, branch `onprem/shift`.

## Proposal claims

- CI Runner receives dynamic, short-lived Harbor/DB credentials valid for about 15 minutes.
- Cosign supports keyless OIDC signing through Fulcio/Rekor.
- Admission verifies signatures against a key obtained from Vault.

## Verified current state

- Vault JWT role `gitlab-ci`: `token_ttl=900`, `token_max_ttl=900`, bound audience `https://vault.lab.local`.
- Harbor CI robot is created by `onprem/scripts/task3-harbor-init.sh` with `duration: -1` and its secret is stored in Vault KV `kv/data/ci/harbor`.
- CI jobs exchange a GitLab OIDC `id_token` for a 15-minute Vault token, then read the same static Harbor robot secret from KV.
- Vault mounts: `agent-registry/`, `cubbyhole/`, `identity/`, `kv/`, `sys/`, `transit/`. No dynamic database or Harbor credential engine is configured.
- No Fulcio, Rekor, CTLog, or TSA service/container is deployed.
- CI signs with `cosign --key hashivault://cosign` and an empty signing configuration; tlog checks are ignored.
- Kyverno pins the exported Vault public key directly in `verify-securepipe-images.yaml`; it does not query Vault during admission.

## Decision

- **Dynamic Harbor/DB credentials: not implemented.** The 15-minute property applies to the Vault token, not the Harbor robot or database credential. Creating a per-job Harbor robot would require an admin-capable broker or a custom Vault secrets engine; giving CI admin credentials would violate least privilege. This remains an explicit limitation.
- **Keyless signing: not implemented.** The lab intentionally uses Vault transit signing because no Fulcio/Rekor trust services exist. This is SLSA L1-style signing with a platform key, not keyless OIDC.
- **Admission key lookup: static pin.** Kyverno verifies with the exported public key embedded in policy. This is deterministic and works offline; realtime Vault lookup is not implemented.

## Do not claim

Do not describe the current lab as using dynamic 15-minute Harbor credentials, keyless signing, public transparency logs, or realtime Vault key lookup. The accurate statement is: short-lived Vault JWT token + static Harbor robot stored in Vault KV + Vault transit signing + static public-key verification in Kyverno.
