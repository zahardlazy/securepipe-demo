# Least-privilege policy for CI signing with the transit key "cosign":
# read key metadata, sign, verify. Nothing else (no key deletion, no rewrap, no other paths).
path "transit/keys/cosign" {
  capabilities = ["read"]
}

path "transit/sign/cosign" {
  capabilities = ["update"]
}

path "transit/verify/cosign" {
  capabilities = ["update"]
}
