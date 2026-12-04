# SecurePipe Flow Monitor: may only read the transit key metadata (no sign/verify, no KV).
path "transit/keys/cosign" {
  capabilities = ["read"]
}
