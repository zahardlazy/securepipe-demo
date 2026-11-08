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

# Read-only access to the CI kubeconfig (k3d serverlb, lab network).
path "kv/data/ci/kubeconfig" {
  capabilities = ["read"]
}

# Read-only access to the DefectDojo API token (batch 12; findings dashboard).
path "kv/data/ci/defectdojo" {
  capabilities = ["read"]
}
