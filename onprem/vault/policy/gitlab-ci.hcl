# Least-privilege policy for the GitLab CI JWT role:
# sign/verify with the transit key "cosign" (incl. the hash-algorithm paths cosign
# uses for prehashed payloads, e.g. transit/sign/cosign/sha2-256) and read the
# Harbor robot secret.
path "transit/keys/cosign" {
  capabilities = ["read"]
}

path "transit/sign/cosign" {
  capabilities = ["update"]
}

path "transit/sign/cosign/*" {
  capabilities = ["update"]
}

path "transit/verify/cosign" {
  capabilities = ["update"]
}

path "transit/verify/cosign/*" {
  capabilities = ["update"]
}

path "kv/data/ci/harbor" {
  capabilities = ["read"]
}

# Deploy: no stored kubeconfig. Vault mints a 15-minute service-account token
# per job; the cluster address and CA are public data.
path "kv/data/ci/cluster" {
  capabilities = ["read"]
}

path "kubernetes/creds/ci-deployer" {
  capabilities = ["update"]
}

# Read-only access to the DefectDojo API token (batch 12; findings dashboard).
path "kv/data/ci/defectdojo" {
  capabilities = ["read"]
}
