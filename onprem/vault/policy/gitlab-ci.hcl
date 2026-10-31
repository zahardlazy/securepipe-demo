# Least-privilege policy for the GitLab CI JWT role:
# sign/verify with the transit key "cosign" and read the Harbor robot secret.
path "transit/keys/cosign" {
  capabilities = ["read"]
}

path "transit/sign/cosign" {
  capabilities = ["update"]
}

path "transit/verify/cosign" {
  capabilities = ["update"]
}

path "kv/data/ci/harbor" {
  capabilities = ["read"]
}
